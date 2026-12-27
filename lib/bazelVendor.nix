# Assembles a Bazel [Vendor Mode] directory utilizing Nix's parallelism and
# incrementality as much as possible.
#
# Bazel's Vendor Mode works by assembling a directory that, when fully
# populated, allows Bazel to perform builds completely offline.  However, the
# command itself is monolithic and kind of opaque.  The vendor directory format
# is fairly straightforward, but the materialization of any non-trivial
# repository requires executing arbitrary Starlark code that may have
# dependencies on other repositories.
#
# Therefore, to avoid invoking Bazel as much as possible, we do the following:
# 1. Construct a repository cache using MODULE.bazel.lock's `registryFileHashes`
#    which then allows Bzlmod graph operations to run without network,
#    minimizing the number of FODs we need.
# 2. Perform Phase 1 materialization: materialize only the Bazel modules (plus
#    archive_overrides and git_overrides), which will then enable offline
#    evaluation of missing repositories via `bazel build --nobuild targets...`.
# 3. Now that scanning for missing repos offline is possible, perform Phase 2
#    materialization: identify well-known repository rule invocations like
#    http_archive and git_repository and lower them to Nix-native fetch +
#    materialization derivations, which further reduces Bazel invocations e.g.
#    simple downloads.  If we cannot identify a well-known rule, fall back to
#    `bazel vendor --repo=...` for materializing single repositories.
#    Most cases here do not require network, but some uglier module
#    extensions/repo rules (such as those calling tools that need network access
#    such as package managers) might do so.  We use the `generatedRepoSpecs`
#    hash for these cases which is kind of like a Bazel-native FOD (hopefully
#    nobody has actually marked a network-accessing module extension as
#    reproducible!).
# 4. Repeat step 3 until a fixed point is reached (because one module
#    extension's generated repository can end up loading Starlark code from
#    another module extension, requiring cascading resolution).
#
# Once both phases are complete and a fixed point is reached, the vendor
# directory is ready to be used in all Bazel derivations.
#
# [Vendor Mode]: https://bazel.build/external/vendor
{
  mkBazelDerivation,
  mkTools,
}:
{
  # The Nixpkgs package set to use for the derivation.
  pkgs,
  # The Bazel derivation to use while vendoring.  If not provided, the default
  # Bazel derivation the library is instantiated with will be used.
  bazel ? null,
  # The workspace source from which a vendor directory is to be assembled.
  src,
  # The targets for which to vendor repositories.  When the fix point is
  # complete, any target in this list will be buildable in a Bazel derivation.
  # Defaults to all targets in the root repository.
  targets ? [ "//..." ],
  # Extra startup arguments to pass to Bazel.  This should be a list of strings.
  # These will be passed to every Bazel invocation.
  bazelStartupArgs ? [ ],
  # Extra arguments to pass to Bazel.  This should be a list of strings.
  # These will be passed to every Bazel invocation.
  #
  # It is recommended to use this for arguments that are not specific to the
  # build command over arguments like `bazelBuildArgs`, because if those
  # arguments change the target platform, subsequent builds may fail with
  # missing repositories.
  bazelCommonArgs ? [ ],
  # Extra build arguments to pass to Bazel when building the target.  This
  # should be a list of strings.  These will only be passed to the Bazel build
  # invocation during build attempts.
  bazelBuildArgs ? [ ],
  # Maximum number of attempts to try fixpointing for before giving up.  Most
  # fixpoints should not take more than a couple attempts, but this is a
  # safeguard against infinite looping.
  maxAttempts ? 10,
  # Attrset that, when a matching key of the form "${gitRemote}@${commit}" is
  # specified, allows using pkgs.fetchgit over Nix's builtins.fetchGit.  This
  # enables shallow clones and sparse checkouts (important if you have large
  # repos).
  #
  # To utilize this, do the following:
  # - Add a key for your git_override like so:
  #
  #   "https://myforge.com/org/repo@fullCommitOid" = lib.fakeHash;
  #
  #   (It is important that you pass a well-formed hash here, even if incorrect.)
  # - Run your derivation and get a hash mismatch error.
  # - Replace `lib.fakeHash` with the hash you just got.
  gitOverrideHashes ? { },
  # Attrset that enables certain repositories to be vendored with network
  # access.  Usually used to tame Bazel repositories (usually triggered via
  # module extensions) that perform ctx.download{,_and_extract}.
  # TODO more explanation here
  repoHashes ? { },
  # Attrset keyed by build system (e.g. `x86_64-linux`, `aarch64-darwin`),
  # mapping to per-repository hashes just like `repoHashes`.  Useful for
  # platform-specific toolchains/repositories whose vendored contents vary by
  # system.  Entries specified here take precedence over ones in `repoHashes`
  # if the same attribute appears in both sets.
  perSystemRepoHashes ? { },
  # Native build inputs to pass to all module materialization derivations.
  # This allows you to supply custom tools for:
  #
  # - `git_override`/`archive_override`'s `patch_tool`/`patch_cmds`
  # - Unhermetic rulesets (my condolences)
  #
  # Keep in mind that anything you include here will become a dependency of
  # *all* external repositories!
  nativeBuildInputs ? [ ],
  # Custom materializers to use as part of vendoring.
  #
  # Custom materializers allow you to:
  # - Provide a replacement for well-known Bazel repository rules to avoid a
  #   `bazel vendor` call entirely.
  # - Otherwise, use the information available in the repository rule attributes
  #   to pre-warm the repository cache to reduce the number of `repoHashes`
  #   entries required.
  #
  # Each entry in `materializers` may be either a single materializer attrset or
  # a (possibly nested) list of materializer attrsets, which should make passing
  # bundles of materializers easier.
  #
  # Each materializer must be an attrset with two attributes:
  # - matchers: A list of {label, rule} attrsets.  label must be the *canonical*
  #   label of the .bzl file that defines the rule, and name must be the name of
  #   the rule.
  # - materialize: The materializer function, see below.
  #
  # The materializer function must accept an attrset with the following
  # attributes:
  # - pkgs: The Nixpkgs package set passed to `bazelVendor`.
  # - src: The workspace source passed to `bazelVendor`.
  # - canonicalName: The canonical name of the repository.
  # - fetchurl {url, hash}: A fetchurl derivation you can use.  You should
  #   prefer this over `pkgs.fetchurl` as it handles things like `%workspace%`
  #   paths correctly.
  # - getBoolAttr attr default: Get a repository rule attribute as a boolean.
  # - getIntAttr attr default: Get a repository rule attribute as an integer.
  # - getStringAttr attr: Get a repository rule attribute as a string.  Defaults
  #     to the empty string.
  # - getStringListAttr attr: Get a repository rule attribute as a list of
  #     strings.  Defaults to the empty list.
  # - getStringDictEntries attr: Get a repository rule attribute as an attrset
  #     to strings.  Defaults to the empty attrset.
  # - getStringListDictEntries attr: Get a repository rule attribute as an
  #     attrset to lists of strings.  Defaults to the empty attrset.
  # - getLabelDictEntries attr: Get a repository rule attribute as an attrset to
  #     lists of label strings.  Defaults to the empty attrset.
  # - labelToLocalPath label: Convert a label to a source workspace-relative
  #     path, or null if it cannot be converted.
  #
  # The function must return an attrset with the following attributes:
  # - needsBazelVendor: Whether the repository must receive a `bazel vendor`
  #   materialization.
  # - repositoryContents: A derivation that builds the repository contents, or
  #   null.  If needsBazelVendor is false, this must be non-null.
  # - repositoryCacheFiles: A list of derivations or {drv, canonicalId} attrsets
  #   that will be materialized as part of the Bazel repository cache.
  materializers ? [ ],
}:
if !builtins.pathExists "${src}/MODULE.bazel" then
  throw "Workspace does not contain a MODULE.bazel.  Make sure src points to the root of a Bzlmod workspace."
else if !builtins.pathExists "${src}/MODULE.bazel.lock" then
  throw "Workspace does not contain a MODULE.bazel.lock.  bazelVendor requires the Bzlmod lockfile to be committed."
else
  let
    inherit (pkgs) lib;
    inherit (mkTools { inherit pkgs; }) bzlmodDeps;

    startupArgs = lib.escapeShellArgs bazelStartupArgs;
    commonArgs = lib.escapeShellArgs bazelCommonArgs;
    buildArgs = lib.escapeShellArgs bazelBuildArgs;

    effectiveRepoHashes =
      repoHashes // (perSystemRepoHashes.${pkgs.stdenv.buildPlatform.system} or { });

    # --- Helpers ---

    canonicalIdFor =
      {
        drv,
        canonicalId ? null,
      }:
      let
        hashKey = if canonicalId != null && canonicalId != "" then canonicalId else (lib.join " " drv.urls);
      in
      "id-${builtins.hashString "sha256" hashKey}";

    # Return link files suitable for `pkgs.linkFarm`.  An optional `canonicalId`
    # can be passed to override the auto-generated one.
    mkRepoCacheLinks =
      entry:
      let
        drv = entry.drv or entry;
        canonicalId = canonicalIdFor {
          inherit drv;
          canonicalId = entry.canonicalId or null;
        };
        hashAlgo = lib.head (lib.splitString "-" drv.hash);
        base16Hash = builtins.convertHash {
          inherit (drv) hash;
          toHashFormat = "base16";
        };

        repositoryCachePath = "content_addressable/${hashAlgo}/${base16Hash}";
      in
      [
        {
          name = "${repositoryCachePath}/file";
          path = drv;
        }
        {
          name = "${repositoryCachePath}/${canonicalId}";
          path = pkgs.emptyFile;
        }
      ];

    mkRepositoryCache = name: files: pkgs.linkFarm name (lib.concatMap mkRepoCacheLinks files);

    sourceDrvsFromSourceJson =
      url: json:
      let
        data = builtins.fromJSON json;
        urls = [ data.url ] ++ (data.mirror_urls or [ ]);

        baseUrl = lib.removeSuffix "source.json" url;
        subPathToDrv =
          subPath: name: integrity:
          pkgs.fetchurl {
            url = "${baseUrl}${subPath}${name}";
            hash = integrity;
          };

        source = pkgs.fetchurl {
          inherit urls;
          hash = data.integrity;
        };
      in
      {
        inherit source;
        patches = lib.mapAttrs (subPathToDrv "patches/") (data.patches or { });
        overlays = lib.mapAttrs (subPathToDrv "overlay/") (data.overlay or { });
      };

    materializeVendorDir =
      {
        canonicalName,
        repositoryCache,
        vendorDir,
      }:
      mkBazelDerivation (
        {
          name = "bzlmod-vendor-${canonicalName}";
          inherit
            pkgs
            src
            bazel
            nativeBuildInputs
            repositoryCache
            vendorDir
            ;

          phases = [
            "unpackPhase"
            "buildPhase"
            "installPhase"
          ];

          buildPhase = ''
            runHook preBuild

            if ! bazel ${startupArgs} --noworkspace_rc --batch \
                  --host_jvm_args=-XX:ActiveProcessorCount=2 \
                  vendor \
                  ${commonArgs} \
                  --jobs=2 \
                  --loading_phase_threads=2 \
                  --repo=@@${canonicalName} \
                  --experimental_repository_downloader_retries=0; then
              echo >&2
              echo "---------------------------------------------------------------------" >&2
              echo '`bazel vendor`'" failed to run.  This can be for one of many reasons:" >&2
              echo >&2
              echo "- This repository depends on a system tool:  Please add the tool to " >&2
              echo "  "'`nativeBuildInputs`'"." >&2
              if ! ${lib.boolToString (effectiveRepoHashes ? ${canonicalName})}; then
                echo "- This repository depends on the network to instantiate.  To resolve this," >&2
                echo "  please first add a new, fake entry to "'`repoHashes`'" (or" >&2
                echo "  "'`perSystemRepoHashes."${pkgs.stdenv.buildPlatform.system}"`'" if platform-specific)" >&2
                echo "  to enable network access for this derivation:" >&2
                echo >&2
                echo "      genovese.lib.bazelVendor {" >&2
                echo "        # ..." >&2
                echo "        repoHashes = {" >&2
                echo "          \"${canonicalName}\" = lib.fakeHash;" >&2
                echo "        };" >&2
                echo "      }" >&2
                echo >&2
                echo "  Afterwards, re-run your Nix command, and replace "'`lib.fakeHash`'" with" >&2
                echo "  the expected hash Nix gives you (the 'got:' line)." >&2
              fi
              echo >&2
              echo "Please inspect the logs above to determine the best course of action." >&2
              exit 1
            fi

            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall

            if [[ -d "$BAZEL_VENDOR_DIR/${canonicalName}" ]]; then
              cp -r --reflink=auto "$BAZEL_VENDOR_DIR/${canonicalName}" "$out"

              # When `bazel vendor` builds a vendor directory, it places a
              # `bazel-external` directory at the top of the vendor directory
              # that points to the external repositories that are not present
              # in the vendor directory (such as `_main`), which enables
              # output base-independent handling of operations like
              # `rctx.symlink` (which would otherwise point into the execroot).
              # Such symlinks then become relative symlinks to the root of the
              # vendor dir.
              #
              # However, the symlink farm we construct for the vendor dir in
              # `mkBazelDerivation` makes this approach non-workable, because
              # the relative symlink is resolved relative to its real path,
              # which is now part of the Nix store instead of the build sandbox.
              #
              # Since `bazel vendor`-based materialization has a hard dependency
              # on the source tree at the moment anyway, we replace those
              # symlinks with either:
              # - Hard copies, when in a FOD (since FODs cannot have references
              #   to other store paths).
              # - Symlinks into the source tree or vendor directory (depending
              #   on the target repository) otherwise.
              while IFS= read -r -d "" link; do
                target="$(readlink "$link")"
                if [[ "$target" =~ ^(\.\./)+bazel-external/([^/]+)/(.*)$ ]]; then
                  target_repo="''${BASH_REMATCH[2]}"
                  target_subpath="''${BASH_REMATCH[3]}"
                  resolved=""
                  if [[ "$target_repo" = "_main" ]]; then
                    resolved="${src}/$target_subpath"
                  elif [[ -e "$BAZEL_VENDOR_DIR/$target_repo/$target_subpath" ]]; then
                    resolved="$(readlink -f "$BAZEL_VENDOR_DIR/$target_repo/$target_subpath")"
                  fi
                  if [[ -n "$resolved" && -e "$resolved" ]]; then
                    chmod u+w "$(dirname "$link")"
                    rm -f "$link"
                    if ${lib.boolToString (effectiveRepoHashes ? ${canonicalName})}; then
                      cp -rL --no-preserve=mode "$resolved" "$link"
                    else
                      ln -s "$resolved" "$link"
                    fi
                  fi
                fi
              done < <(find "$out" -type l -print0)
            else
              # If `bazel vendor` succeeded yet there is no repo, it is likely
              # that this repository was called wih `local = True` or
              # `configure = True`, meaning it is intended to be regenerated at
              # build time locally and is never vendored by `bazel vendor`.
              # We call such repos "immaterial repos" and don't include them in
              # the final vendor directory.
              mkdir -p "$out"
              touch "$out/.genovese-immaterial-repo"
            fi

            runHook postInstall
          '';

          passthru = {
            inherit canonicalName;
          };
        }
        // (lib.optionalAttrs (effectiveRepoHashes ? ${canonicalName}) {
          outputHash = effectiveRepoHashes.${canonicalName};
          outputHashMode = "nar";
        })
      );

    mkVendorDir =
      name: repos:
      pkgs.runCommand name { } (
        ''
          mkdir -p "$out"
          touch "$out/VENDOR.bazel"
        ''
        + lib.concatStringsSep "\n" (
          lib.mapAttrsToList (canonicalName: repo: ''
            if [[ ! -e "${repo}/.genovese-immaterial-repo" ]]; then
              ln -s "${repo}" "$out/${canonicalName}"
              echo 'pin("@@${canonicalName}")' >> "$out/VENDOR.bazel"
            fi
          '') repos
        )
      );

    # --- File and module sources ---

    labelToLocalPath =
      label:
      if (lib.hasPrefix "@" label) && !(lib.hasPrefix "@//" label) && !(lib.hasPrefix "@@//" label) then
        null
      else
        let
          stripped =
            if lib.hasPrefix "@@//" label then
              lib.removePrefix "@@//" label
            else if lib.hasPrefix "@//" label then
              lib.removePrefix "@//" label
            else if lib.hasPrefix "//" label then
              lib.removePrefix "//" label
            else if lib.hasPrefix ":" label then
              lib.removePrefix ":" label
            else
              label;
          parts = lib.splitString ":" stripped;
        in
        if lib.length parts == 2 then
          if lib.elemAt parts 0 == "" then
            lib.elemAt parts 1
          else
            "${lib.elemAt parts 0}/${lib.elemAt parts 1}"
        else
          stripped;

    fileSource =
      { type, ... }@args:
      if type == "inline" then
        builtins.toFile "inline-content" args.content
      else if type == "local" then
        let
          relativePath = labelToLocalPath args.label;
        in
        if relativePath == null then
          throw ''
            Label "${args.label}" references an external repository, which is currently
            unsupported.  If you have a use-case, please file a bug report.  Thanks!
          ''
        else
          "${src}/${relativePath}"
      else if type == "remote" then
        pkgs.fetchurl {
          inherit (args) urls hash;
        }
      else
        throw "Unknown file source type: ${type}";

    # --- First-Party Materializers ---

    materializeHttpArchive = import ./bazelVendor/materializeHttpArchive.nix { inherit lib; };
    materializeHttpFile = import ./bazelVendor/materializeHttpFile.nix { inherit lib; };
    materializeHttpJar = import ./bazelVendor/materializeHttpJar.nix { inherit lib; };
    # FIXME: Normalize the imports of this somehow
    materializeGitRepository = import ./bazelVendor/materializeGitRepository.nix {
      inherit
        pkgs
        nativeBuildInputs
        fileSource
        gitOverrideHashes
        ;
    };

    # --- Stage 1 ---

    moduleBazelLock = builtins.fromJSON (builtins.readFile "${src}/MODULE.bazel.lock");

    # For stage 1 graph construction, everything in registryFileHashes must be present
    # in a content-addressed repository cache.  Part of the repository cache is
    # the sources reported by source.json files.
    stage1RegistryFiles =
      lib.mapAttrs
        (
          url: hash:
          let
            sriHash = builtins.convertHash {
              inherit hash;
              toHashFormat = "sri";
              hashAlgo = "sha256";
            };
          in
          pkgs.fetchurl {
            inherit url;
            hash = sriHash;
          }
        )
        # To prevent repeated failed registry lookups, Bazel records `null`
        # (Bazel 8) or `"not found"` (Bazel 9) when one registry (out of
        # multiple) returns a 404 for a source file.  We only care about the
        # positive hits, so filter out negative entries.
        (lib.filterAttrs (_: h: h != null && h != "not found") moduleBazelLock.registryFileHashes);

    stage1Sources =
      let
        sourceJsons = lib.filterAttrs (url: _: lib.hasSuffix "/source.json" url) stage1RegistryFiles;
        sourceDrvs = lib.mapAttrsToList (
          url: file: sourceDrvsFromSourceJson url (builtins.readFile file)
        ) sourceJsons;
      in
      lib.concatMap (
        sourceDrv:
        [ sourceDrv.source ] ++ (lib.attrValues sourceDrv.patches) ++ (lib.attrValues sourceDrv.overlays)
      ) sourceDrvs;

    stage1Deps =
      let
        nixFile = pkgs.stdenvNoCC.mkDerivation {
          name = "bzlmod-stage1-deps";
          dontUnpack = true;

          nativeBuildInputs = [ bzlmodDeps ];

          phases = [
            "installPhase"
          ];
          installPhase = ''
            runHook preInstall

            bzlmod-deps module "${src}/MODULE.bazel" > $out

            runHook postInstall
          '';
        };

        registrySource = _: null;
      in
      (import nixFile {
        inherit fileSource registrySource;
        archiveSource = args: materializeHttpArchive.materializer (args // { inherit pkgs; });
        gitSource = materializeGitRepository.materializer;
      }).modules;

    stage1RepoSpecs = lib.genAttrs' (lib.filter (dep: dep.source != null) stage1Deps) (
      dep: lib.nameValuePair dep.canonicalName dep.source
    );

    # --- Stage 2 ---

    # Fetch a URL (or list of mirror URLs), resolving workspace-local `file://`
    # URLs from `${src}` instead of passing them through to `pkgs.fetchurl`.
    #
    # This is necessary because during analysis, %workspace% placeholders in
    # paths are resolved to /build/source under the Nix build sandbox (which may
    # not necessarily contain the source tree in all derivations).
    fetchRepoUrl =
      {
        url ? null,
        urls ? lib.optional (url != null) url,
        hash,
      }:
      let
        fileMatches = lib.concatMap (
          u:
          let
            m = builtins.match "file:///+build/source/(.*)" u;
          in
          if m != null then [ (builtins.head m) ] else [ ]
        ) urls;
      in
      if fileMatches != [ ] then
        "${src}/${builtins.head fileMatches}"
      else
        pkgs.fetchurl {
          inherit urls hash;
        };

    materializationOf =
      repository:
      let
        ruleName = repository.repoRuleName or "";
        ruleLabel = repository.repoRuleBzlLabel or "";
        inherit (repository) canonicalName;

        getRepoAttr = attr: lib.findFirst (a: a.name == attr) null (repository.attribute or [ ]);
        getStringAttr =
          attr:
          let
            a = getRepoAttr attr;
          in
          if a != null then (a.stringValue or "") else "";
        getIntAttr =
          attr: default:
          let
            a = getRepoAttr attr;
          in
          if a != null && a ? intValue then a.intValue else default;
        getBoolAttr =
          attr: default:
          let
            a = getRepoAttr attr;
          in
          if a != null && a ? booleanValue then a.booleanValue else default;
        getStringListAttr =
          attr:
          let
            a = getRepoAttr attr;
          in
          if a != null then (a.stringListValue or [ ]) else [ ];
        getStringDictEntries =
          attr:
          let
            a = getRepoAttr attr;
          in
          if a != null then (a.stringDictValue or [ ]) else [ ];
        getStringListDictEntries =
          attr:
          let
            a = getRepoAttr attr;
          in
          if a != null then (a.stringListDictValue or [ ]) else [ ];
        getLabelDictEntries =
          attr:
          let
            a = getRepoAttr attr;
          in
          if a != null then (a.labelDictUnaryValue or [ ]) else [ ];

        allMaterializers = [
          materializeHttpArchive
          materializeHttpFile
          materializeHttpJar
          materializeGitRepository
        ]
        ++ lib.flatten materializers;

        matchingMaterializer = lib.findFirst (
          materializer:
          lib.any (matcher: matcher.label == ruleLabel && matcher.rule == ruleName) materializer.matchers
        ) null allMaterializers;
      in
      if matchingMaterializer != null then
        (matchingMaterializer.materialize {
          inherit pkgs src canonicalName;
          fetchurl = fetchRepoUrl;

          inherit
            getBoolAttr
            getIntAttr
            getStringAttr
            getStringListAttr
            getStringDictEntries
            getStringListDictEntries
            getLabelDictEntries
            labelToLocalPath
            ;
        })
      # TODO: It may be possible to infer ctx.download-only rules like `rules_python`'s
      #       `python_repository` through the `integrity` and `url` attributes, but
      #       a potential false positive risk is too high.  Perhaps look into inferring
      #       them later.
      else
        {
          needsBazelVendor = true;
          repositoryContents = null;
          repositoryCacheFiles = [ ];
        };

    parseRepoSpecsFile =
      file:
      let
        lines = lib.filter (l: l != "") (
          lib.splitString "\n" (builtins.unsafeDiscardStringContext (builtins.readFile file))
        );
      in
      lib.genAttrs' lines (
        line:
        let
          repository = builtins.fromJSON line;
        in
        lib.nameValuePair repository.canonicalName (materializationOf repository)
      );

    # Given a list of canonical repo names to materialize, on top of the given
    # base repository cache and vendor repos, first materialize any Nix-based
    # repos, then dispatch `materializeVendorDir` for all remaining specs
    # needing Bazel vendor, in parallel.
    materializeManyRepos =
      {
        canonicalNames,
        baseRepositoryCacheFiles,
        baseVendorRepos,
        discoveredRepoSpecs,
      }:
      let
        repoFetchSpecs = lib.map (canonicalName: {
          name = canonicalName;
          spec =
            discoveredRepoSpecs.${canonicalName} or {
              needsBazelVendor = true;
              repositoryContents = null;
              repositoryCacheFiles = [ ];
            };
        }) canonicalNames;

        materializeParams =
          lib.foldl'
            (
              acc:
              {
                name,
                spec,
              }:
              {
                repositoryCacheFiles = acc.repositoryCacheFiles ++ spec.repositoryCacheFiles;
                vendorRepos =
                  acc.vendorRepos
                  // lib.optionalAttrs (!spec.needsBazelVendor && spec.repositoryContents != null) {
                    ${name} = spec.repositoryContents;
                  };
                reposToMaterialize = acc.reposToMaterialize ++ lib.optional spec.needsBazelVendor name;
              }
            )
            {
              repositoryCacheFiles = baseRepositoryCacheFiles;
              vendorRepos = baseVendorRepos;
              reposToMaterialize = [ ];
            }
            repoFetchSpecs;

        nextRepositoryCache = mkRepositoryCache "bzlmod-stage2-next-repo-cache" materializeParams.repositoryCacheFiles;
        interimVendorDir = mkVendorDir "bzlmod-stage2-interim-vendor-dir" materializeParams.vendorRepos;
        newVendorRepos = lib.genAttrs materializeParams.reposToMaterialize (
          canonicalName:
          materializeVendorDir {
            inherit canonicalName;
            repositoryCache = nextRepositoryCache;
            vendorDir = interimVendorDir;
          }
        );
      in
      {
        repositoryCache = nextRepositoryCache;
        repositoryCacheFiles = materializeParams.repositoryCacheFiles;
        vendorRepos = materializeParams.vendorRepos // newVendorRepos;
      };

    stage2FixpointLayer =
      {
        attempt,
        repositoryCacheFiles,
        vendorRepos,
        discoveredRepoSpecs,
      }:
      if attempt > maxAttempts then
        throw ''
          bazelVendor stage 2 reached the maximum number of fixpoint attempts (${toString maxAttempts}).
          This usually means your build is failing analysis, but it also likely means that
          there's a bug.  Try increasing `maxAttempts`, or file a bug report (ideally with
          a minimal reproducer).
        ''
      else
        let
          currentRepositoryCache = mkRepositoryCache "bzlmod-stage2-repo-cache" repositoryCacheFiles;
          currentVendorDir = mkVendorDir "bzlmod-stage2-vendor-dir" vendorRepos;

          buildAttempt = mkBazelDerivation {
            pname = "bzlmod-stage2-build-attempt";
            version = toString attempt;

            inherit
              pkgs
              src
              bazel
              nativeBuildInputs
              ;
            repositoryCache = currentRepositoryCache;
            vendorDir = currentVendorDir;

            phases = [
              "unpackPhase"
              "installPhase"
            ];

            installPhase = ''
              runHook preInstall

              mkdir -p "$out"
              if bazel ${startupArgs} build ${lib.concatStringsSep " " targets} \
                ${commonArgs} \
                ${buildArgs} \
                --nobuild \
                --keep_going \
                --experimental_repository_downloader_retries=0 \
                --build_event_json_file="$out/bep.json"; then
                touch "$out/SUCCESS"

                # To materialize the remaining meaningful repos (which were
                # materialized network-free), find only the repos that Bazel
                # would vendor itself (i.e., not immaterial repos), and instruct
                # the final vendor dir operation to just materialize those.
                #
                # Doing this at the individual repo level is much costlier than
                # doing it with a warm Bazel.

                shopt -s nullglob
                unvendored_repos=()
                unvendored_args=()
                for entry in "$(bazel ${startupArgs} info output_base)"/external/*; do
                  repo_name="$(basename "$entry")"
                  if ! [[ -d "$entry" ]] || [[ "$repo_name" = "bazel_tools" ]] || [[ "$repo_name" = "_main" ]]; then
                    continue
                  fi

                  if ! [[ -e "$BAZEL_VENDOR_DIR/$repo_name" ]]; then
                    unvendored_repos+=("$repo_name")
                    unvendored_args+=("--repo=@@$repo_name")
                  fi
                done

                if (( ''${#unvendored_args[@]} > 0 )); then
                  bazel ${startupArgs} vendor \
                    ${commonArgs} \
                    --experimental_repository_downloader_retries=0 \
                    "''${unvendored_args[@]}"
                fi

                touch "$out/external-repos.txt"
                for entry in "$BAZEL_VENDOR_DIR"/*; do
                  repo_name="$(basename "$entry")"
                  if ! [[ -d "$entry" ]] || [[ "$repo_name" = "bazel-external" ]] || [[ "$repo_name" = "_registries" ]]; then
                    continue
                  fi
                  echo "$repo_name" >> "$out/external-repos.txt"
                done
              fi

              # Collect repository specs from the warm Bazel server for just the
              # repositories touched by this attempt:
              # - Bazel 9+: dump Skyframe `REPO_DEFINITION` values filtered to
              #   touched repos (avoids Bazel's `dump --skyframe=value` NPE on
              #   errored nodes and never triggers unrelated/cascading module
              #   extensions).
              # - Bazel 8.4–8.9 (no `REPO_DEFINITION` SkyKeys): fall back to
              #   `bazel mod show_repo --output=streamed_jsonproto`.
              # - Bazel < 8.4: leaves `repo-specs.json` empty and falls back to
              #   `bazel vendor --repo=...`.
              # TODO: File upstream Bazel bug for the NullPointerException
              : > "$TMPDIR/repo-definitions.dump"
              : > "$out/repo-specs.json"
              if [[ -e "$out/SUCCESS" ]]; then
                bazel ${startupArgs} dump \
                  ${commonArgs} \
                  --experimental_ui_max_stdouterr_bytes=-1 \
                  --skyframe=value \
                  --skykey_filter='^REPO_DEFINITION:' \
                  > "$TMPDIR/repo-definitions.dump" 2>/dev/null || true
                ${lib.getExe bzlmodDeps} repo-definitions "$TMPDIR/repo-definitions.dump" \
                  > "$out/repo-specs.json" || true

                if ! [[ -s "$out/repo-specs.json" ]]; then
                  new_vendored_args=()
                  for repo_name in "''${unvendored_repos[@]}"; do
                    if [[ -d "$BAZEL_VENDOR_DIR/$repo_name" ]]; then
                      new_vendored_args+=("@@$repo_name")
                    fi
                  done
                  if (( ''${#new_vendored_args[@]} > 0 )); then
                    bazel ${startupArgs} mod show_repo \
                      ${commonArgs} \
                      --include_builtin \
                      --output=streamed_jsonproto \
                      --lockfile_mode=update \
                      --experimental_repository_downloader_retries=0 \
                      "''${new_vendored_args[@]}" \
                      >> "$out/repo-specs.json" 2>/dev/null || true
                  fi
                fi
              else
                ${lib.getExe pkgs.jq} -r '
                  .progress.stderr? // empty
                  | scan("An error occurred during the fetch of repository \u0027([^\u0027]+)\u0027:")
                  | .[0]
                ' "$out/bep.json" | sort -u > "$TMPDIR/fetched-repos.txt"

                ${lib.getExe pkgs.jq} -r '
                  select(.aborted.reason? == "LOADING_FAILURE")
                  | .id.unconfiguredLabel.label? // empty
                  | select(startswith("//external:"))
                  | ltrimstr("//external:")
                ' "$out/bep.json" | sort -u > "$TMPDIR/label-repos.txt"

                sort -u "$TMPDIR/fetched-repos.txt" "$TMPDIR/label-repos.txt" \
                  > "$out/failed-repos.txt"

                fetched_pattern="$(
                  sed 's/[][\.^$*+?(){}|\\]/\\&/g' "$TMPDIR/fetched-repos.txt" \
                    | paste -sd'|' - || true
                )"
                if [[ -n "$fetched_pattern" ]]; then
                  bazel ${startupArgs} dump \
                    ${commonArgs} \
                    --experimental_ui_max_stdouterr_bytes=-1 \
                    --skyframe=value \
                    --skykey_filter="^REPO_DEFINITION:@@($fetched_pattern)$" \
                    >> "$TMPDIR/repo-definitions.dump" 2>/dev/null || true
                fi

                extra_pattern="$(
                  comm -13 "$TMPDIR/fetched-repos.txt" "$TMPDIR/label-repos.txt" \
                    | sed 's/[][\.^$*+?(){}|\\]/\\&/g' \
                    | paste -sd'|' - || true
                )"
                if [[ -n "$extra_pattern" ]]; then
                  bazel ${startupArgs} dump \
                    ${commonArgs} \
                    --experimental_ui_max_stdouterr_bytes=-1 \
                    --skyframe=value \
                    --skykey_filter="^REPO_DEFINITION:@@($extra_pattern)$" \
                    >> "$TMPDIR/repo-definitions.dump" 2>/dev/null || true
                fi

                ${lib.getExe bzlmodDeps} repo-definitions "$TMPDIR/repo-definitions.dump" \
                  > "$out/repo-specs.json" || true

                if ! [[ -s "$out/repo-specs.json" ]]; then
                  mapfile -t fetched_args < <(sed 's/^/@@/' "$TMPDIR/fetched-repos.txt")
                  if (( ''${#fetched_args[@]} > 0 )); then
                    bazel ${startupArgs} mod show_repo \
                      ${commonArgs} \
                      --include_builtin \
                      --output=streamed_jsonproto \
                      --lockfile_mode=update \
                      --experimental_repository_downloader_retries=0 \
                      "''${fetched_args[@]}" \
                      >> "$out/repo-specs.json" 2>/dev/null || true
                  fi

                  mapfile -t extra_args < <(comm -13 "$TMPDIR/fetched-repos.txt" "$TMPDIR/label-repos.txt" | sed 's/^/@@/')
                  if (( ''${#extra_args[@]} > 0 )); then
                    bazel ${startupArgs} mod show_repo \
                      ${commonArgs} \
                      --include_builtin \
                      --output=streamed_jsonproto \
                      --lockfile_mode=update \
                      --experimental_repository_downloader_retries=0 \
                      "''${extra_args[@]}" \
                      >> "$out/repo-specs.json" 2>/dev/null || true
                  fi
                fi
              fi

              runHook postInstall
            '';
          };

          attemptRepoSpecs = parseRepoSpecsFile "${buildAttempt}/repo-specs.json";
          nextDiscoveredRepoSpecs = discoveredRepoSpecs // attemptRepoSpecs;
        in
        if builtins.pathExists "${buildAttempt}/SUCCESS" then
          # Amazing, we actually created a full Bazel vendor directory!
          # Pick up any repos that were materialized during the last batch and
          # construct the final vendorDir.
          let
            allMaterializedRepos = lib.filter (l: l != "") (
              lib.splitString "\n" (
                builtins.unsafeDiscardStringContext (builtins.readFile "${buildAttempt}/external-repos.txt")
              )
            );
            missingMaterializedRepos = lib.filter (
              canonicalName: !(vendorRepos ? ${canonicalName})
            ) allMaterializedRepos;

            finalBatch = materializeManyRepos {
              canonicalNames = missingMaterializedRepos;
              baseRepositoryCacheFiles = repositoryCacheFiles;
              baseVendorRepos = vendorRepos;
              discoveredRepoSpecs = nextDiscoveredRepoSpecs;
            };
          in
          (mkVendorDir "genovese-bazel-vendor" finalBatch.vendorRepos).overrideAttrs {
            passthru.repositoryCache = finalBatch.repositoryCache;
          }
        else
          let
            failedRepoNames = lib.filter (l: l != "") (
              lib.splitString "\n" (
                builtins.unsafeDiscardStringContext (builtins.readFile "${buildAttempt}/failed-repos.txt")
              )
            );

            reposToMaterialize = lib.filter (canonicalName: !(vendorRepos ? ${canonicalName})) failedRepoNames;
          in
          if failedRepoNames == [ ] then
            throw ''
              Bazel build failed without revealing any new repositories to materialize.

              Usually this means that there is an error in the build definition itself,
              outside of genovese.nix.  If Bazel works normally outside of Nix, however,
              please file a bug report, ideally with a minimal reproducer.  Thanks, and
              sorry for the trouble!

              You can see the relevant logs by running:

                  nix log ${buildAttempt.drvPath}
            ''
          else if reposToMaterialize == [ ] then
            throw ''
              Bazel build failed on repositories that were already materialized:

                  @@${lib.join ", @@" failedRepoNames}

              You can see the relevant logs by running:

                  nix log ${buildAttempt.drvPath}
            ''
          else
            let
              materializationResult = materializeManyRepos {
                canonicalNames = reposToMaterialize;
                baseRepositoryCacheFiles = repositoryCacheFiles;
                baseVendorRepos = vendorRepos;
                discoveredRepoSpecs = nextDiscoveredRepoSpecs;
              };
            in
            stage2FixpointLayer {
              attempt = attempt + 1;
              repositoryCacheFiles = materializationResult.repositoryCacheFiles;
              vendorRepos = materializationResult.vendorRepos;
              discoveredRepoSpecs = nextDiscoveredRepoSpecs;
            };

    # Since we already know that any repository that is part of `repoHashes`/
    # `perSystemRepoHashes` will be requested at some point by a build attempt,
    # eagerly materialize them in addition to the Stage 1 repositories.  This
    # usually cuts a significant chunk of build attempts during fixpointing.
    stage1Materializations = materializeManyRepos {
      canonicalNames = lib.unique (
        (lib.attrNames stage1RepoSpecs) ++ (builtins.attrNames effectiveRepoHashes)
      );
      baseRepositoryCacheFiles = (lib.attrValues stage1RegistryFiles) ++ stage1Sources;
      baseVendorRepos = { };
      discoveredRepoSpecs = stage1RepoSpecs;
    };
  in
  stage2FixpointLayer {
    attempt = 1;
    inherit (stage1Materializations) repositoryCacheFiles vendorRepos;
    discoveredRepoSpecs = { };
  }
