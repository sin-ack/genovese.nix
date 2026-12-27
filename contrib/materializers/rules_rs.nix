# Materializers for `rules_rs` (`crate_repository` and `registry_config_repository`).
#
# - `crate_repository`: Pre-warms Bazel's repository cache with downloaded
#   `.crate` tarballs so that `bazel vendor` can extract, patch, and generate
#   `BUILD.bazel` files offline without needing `repoHashes` entries for every
#   crate.
# - `registry_config_repository`: Materializes the registry download URL
#   template (`//:dl`) purely in Nix so no `repoHashes` entry is needed for
#   fetching `<registry>/config.json`.
{ lib }:
{
  registries ? { },
}:
let
  defaultRegistryTemplates = {
    "sparse+https://index.crates.io/" = "https://static.crates.io/crates/{crate}/{version}/download";
  };

  registryTemplates = defaultRegistryTemplates // registries;

  registryPathPrefix =
    crate:
    let
      len = builtins.stringLength crate;
    in
    if len == 0 then
      throw "Empty crate name in rules_rs crate_repository"
    else if len == 1 then
      "1"
    else if len == 2 then
      "2"
    else if len == 3 then
      "3/${builtins.substring 0 1 crate}"
    else
      "${builtins.substring 0 2 crate}/${builtins.substring 2 2 crate}";

  expandDownloadTemplate =
    {
      template,
      crate,
      version,
      checksum,
    }:
    lib.replaceStrings
      [
        "{crate}"
        "{version}"
        "{prefix}"
        "{lowerprefix}"
        "{sha256-checksum}"
      ]
      [
        crate
        version
        (registryPathPrefix crate)
        (registryPathPrefix (lib.toLower crate))
        checksum
      ]
      template;

  crateRepository = {
    matchers = [
      {
        label = "@@rules_rs+//rs/private:crate_repository.bzl";
        rule = "crate_repository";
      }
    ];

    materialize =
      {
        fetchurl,
        getStringAttr,
        ...
      }:
      let
        crateName = getStringAttr "crate_name";
        version = getStringAttr "version";
        checksum = getStringAttr "checksum";
        source = getStringAttr "source";

        template = registryTemplates.${source} or null;
        sriHash =
          if checksum != "" then
            builtins.convertHash {
              hash = checksum;
              hashAlgo = "sha256";
              toHashFormat = "sri";
            }
          else
            null;

        crateDrv =
          if crateName != "" && version != "" && sriHash != null && template != null then
            fetchurl {
              url = expandDownloadTemplate {
                inherit template version checksum;
                crate = crateName;
              };
              hash = sriHash;
            }
          else
            null;
      in
      {
        needsBazelVendor = true;
        repositoryContents = null;
        repositoryCacheFiles = lib.optional (crateDrv != null) crateDrv;
      };
  };

  registryConfigRepository = {
    matchers = [
      {
        label = "@@rules_rs+//rs/private:registry_config_repository.bzl";
        rule = "registry_config_repository";
      }
    ];

    materialize =
      {
        pkgs,
        canonicalName,
        getStringAttr,
        ...
      }:
      let
        source = getStringAttr "source";
        template = registryTemplates.${source} or null;
      in
      if template != null then
        {
          needsBazelVendor = false;
          repositoryContents =
            pkgs.runCommand
              "bzlmod-rules_rs-registry-config-${lib.strings.sanitizeDerivationName canonicalName}"
              { }
              ''
                mkdir -p "$out"
                cp "${builtins.toFile "dl" template}" "$out/dl"
                cp "${builtins.toFile "BUILD.bazel" "exports_files(['dl'])\n"}" "$out/BUILD.bazel"
                touch "$out/REPO.bazel"
              '';
          repositoryCacheFiles = [ ];
        }
      else
        {
          needsBazelVendor = true;
          repositoryContents = null;
          repositoryCacheFiles = [ ];
        };
  };

  produceToolSuburl =
    {
      tool,
      version,
      triple ? "",
      isoDate ? "",
    }:
    let
      toolPath = lib.concatStringsSep "-" (
        lib.filter (p: p != "") [
          tool
          version
          triple
        ]
      );
    in
    if isoDate != "" && (version == "beta" || version == "nightly") then
      "${isoDate}/${toolPath}"
    else
      toolPath;

  mkRustToolMaterializer =
    {
      bzlFile,
      rule,
      tool,
      hasTriple ? true,
      hasRustc ? false,
    }:
    {
      matchers = [
        {
          label = "@@rules_rs+//rs/private:${bzlFile}";
          inherit rule;
        }
      ];

      materialize =
        {
          fetchurl,
          getStringAttr,
          getStringListAttr,
          ...
        }:
        let
          triple = if hasTriple then getStringAttr "triple" else "";
          version = getStringAttr "version";
          isoDate = getStringAttr "iso_date";
          sha256 = getStringAttr "sha256";
          rustcSha256 = if hasRustc then getStringAttr "rustc_sha256" else "";
          urlTemplates =
            let
              u = getStringListAttr "urls";
            in
            if u != [ ] then u else [ "https://static.rust-lang.org/dist/{}.tar.xz" ];

          fetchTool =
            t: h:
            let
              suburl = produceToolSuburl {
                tool = t;
                inherit version triple isoDate;
              };
            in
            fetchurl {
              urls = lib.map (tmpl: lib.replaceStrings [ "{}" ] [ suburl ] tmpl) urlTemplates;
              hash = builtins.convertHash {
                hash = h;
                hashAlgo = "sha256";
                toHashFormat = "sri";
              };
            };

          toolDrvs =
            (lib.optional (version != "" && sha256 != "") (fetchTool tool sha256))
            ++ (lib.optional (hasRustc && version != "" && rustcSha256 != "") (fetchTool "rustc" rustcSha256));
        in
        {
          needsBazelVendor = true;
          repositoryContents = null;
          repositoryCacheFiles = toolDrvs;
        };
    };

  rustToolMaterializers = [
    (mkRustToolMaterializer {
      bzlFile = "cargo_repository.bzl";
      rule = "cargo_repository";
      tool = "cargo";
    })
    (mkRustToolMaterializer {
      bzlFile = "rustc_repository.bzl";
      rule = "rustc_repository";
      tool = "rustc";
    })
    (mkRustToolMaterializer {
      bzlFile = "stdlib_repository.bzl";
      rule = "stdlib_repository";
      tool = "rust-std";
    })
    (mkRustToolMaterializer {
      bzlFile = "clippy_repository.bzl";
      rule = "clippy_repository";
      tool = "clippy";
      hasRustc = true;
    })
    (mkRustToolMaterializer {
      bzlFile = "rustfmt_repository.bzl";
      rule = "rustfmt_repository";
      tool = "rustfmt";
      hasRustc = true;
    })
    (mkRustToolMaterializer {
      bzlFile = "rust_analyzer_repository.bzl";
      rule = "rust_analyzer_repository";
      tool = "rust-analyzer";
      hasRustc = true;
    })
    (mkRustToolMaterializer {
      bzlFile = "rust_src_repository.bzl";
      rule = "rust_src_repository";
      tool = "rust-src";
      hasTriple = false;
    })
  ];
in
[
  crateRepository
  registryConfigRepository
]
++ rustToolMaterializers
