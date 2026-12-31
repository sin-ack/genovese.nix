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
  lib,
  mkBazelDerivation,
  mkTools,
  commonBazelStartupArgs,
  commonBazelCommonArgs,
  commonBazelBuildArgs,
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
  # A materializer may also optionally define:
  # - bazelCommonArgs: Either a list of strings or a function `{ pkgs, src }`
  #   returning a list of strings, appended to `bazelCommonArgs` for every Bazel
  #   invocation during vendoring.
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
  # Extra fixed-output derivations (such as `pkgs.fetchurl`) to pre-populate
  # into Bazel's `--repository_cache`.  Useful for `reproducible = True` module
  # extensions that call `module_ctx.download()` with a pinned `sha256` (which
  # are not recorded in `MODULE.bazel.lock` and cannot be intercepted as
  # repository rules).
  extraRepositoryCacheFiles ? [ ],
  # Whether to unpack the source directory before attempting a build.  This will
  # incur one source-tree copy per attempt.
  #
  # This might be required if, for some reason, your build writes to the source
  # directory (through a Bazel BES/execution log option, through a workspace
  # status file, etc.).  It is recommended to fix your build to not do this
  # (or to put it behind a config) instead.
  unpackSourceDir ? false,
}:
if !builtins.pathExists "${src}/MODULE.bazel" then
  throw "Workspace does not contain a MODULE.bazel.  Make sure src points to the root of a Bzlmod workspace."
else if !builtins.pathExists "${src}/MODULE.bazel.lock" then
  throw "Workspace does not contain a MODULE.bazel.lock.  bazelVendor requires the Bzlmod lockfile to be committed."
else
  let
    inherit (mkTools { inherit pkgs; }) bzlmodDeps;

    canonicalIdFor =
      {
        drv,
        hashAlgo,
        canonicalId ? null,
      }:
      let
        hashKey = if canonicalId != null && canonicalId != "" then canonicalId else (lib.join " " drv.urls);
      in
      "id-${builtins.hashString hashAlgo hashKey}";

    # Return link files suitable for `pkgs.linkFarm`.  An optional `canonicalId`
    # can be passed to override the auto-generated one.
    mkRepoCacheLinks =
      entry:
      let
        drv = entry.drv or entry;
        hashAlgo = lib.head (lib.splitString "-" drv.hash);
        canonicalId = canonicalIdFor {
          inherit drv hashAlgo;
          canonicalId = entry.canonicalId or null;
        };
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

    builtinMaterializers = import ./materializers {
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
        archiveSource = args: builtinMaterializers.httpArchive.materializer (args // { inherit pkgs; });
        gitSource = builtinMaterializers.gitRepository.materializer;
      }).modules;

    stage1RepoSpecs = lib.genAttrs' (lib.filter (dep: dep.source != null) stage1Deps) (
      dep: lib.nameValuePair dep.canonicalName dep.source
    );

    # --- Stage 2 ---

    mkRepositoryCache = name: files: pkgs.linkFarm name (lib.concatMap mkRepoCacheLinks files);
    mkVendorDir = import ./mkVendorDir.nix { inherit lib; };
    materializationOf = import ./materializationOf.nix {
      inherit lib builtinMaterializers labelToLocalPath;
    };
    materializeVendorDirs = import ./materializeVendorDirs.nix { inherit lib mkBazelDerivation; };
    materializeManyRepos = import ./materializeManyRepos.nix {
      inherit
        lib
        mkRepositoryCache
        mkVendorDir
        materializeVendorDirs
        ;
    };
    stage2FixpointLayer = import ./stage2FixpointLayer.nix {
      inherit
        lib
        mkBazelDerivation
        mkRepositoryCache
        mkVendorDir
        materializeManyRepos
        bzlmodDeps
        materializationOf
        ;
    };

    # --- Bootstrap ---

    flatMaterializers = lib.flatten materializers;
    materializerCommonArgs = lib.concatMap (
      m:
      if m ? bazelCommonArgs then
        if builtins.isFunction m.bazelCommonArgs then
          m.bazelCommonArgs { inherit pkgs src; }
        else
          m.bazelCommonArgs
      else
        [ ]
    ) flatMaterializers;

    startupArgs = lib.escapeShellArgs (commonBazelStartupArgs ++ bazelStartupArgs);
    commonArgs = lib.escapeShellArgs (
      commonBazelCommonArgs ++ bazelCommonArgs ++ materializerCommonArgs
    );
    buildArgs = lib.escapeShellArgs (commonBazelBuildArgs ++ bazelBuildArgs);

    effectiveRepoHashes =
      repoHashes // (perSystemRepoHashes.${pkgs.stdenv.buildPlatform.system} or { });

    # Since we already know that any repository that is part of `repoHashes`/
    # `perSystemRepoHashes` will be requested at some point by a build attempt,
    # eagerly materialize them in addition to the Stage 1 repositories.  This
    # usually cuts a significant chunk of build attempts during fixpointing.
    stage1Materializations = materializeManyRepos {
      inherit
        startupArgs
        commonArgs
        pkgs
        src
        bazel
        nativeBuildInputs
        ;
      repoHashes = effectiveRepoHashes;

      canonicalNames = lib.unique (
        (lib.attrNames stage1RepoSpecs) ++ (builtins.attrNames effectiveRepoHashes)
      );
      baseRepositoryCacheFiles =
        (lib.attrValues stage1RegistryFiles) ++ stage1Sources ++ extraRepositoryCacheFiles;
      baseVendorRepos = { };
      baseVendorRepoBatches = [ ];
      baseBatchedRepoNames = { };
      discoveredRepoSpecs = stage1RepoSpecs;
    };
  in
  (stage2FixpointLayer {
    inherit
      pkgs
      src
      bazel
      nativeBuildInputs
      startupArgs
      commonArgs
      buildArgs
      targets
      maxAttempts
      materializers
      ;
    repoHashes = effectiveRepoHashes;
    inherit unpackSourceDir;

    attempt = 1;
    inherit (stage1Materializations)
      repositoryCacheFiles
      vendorRepos
      vendorRepoBatches
      batchedRepoNames
      ;
    discoveredRepoSpecs = { };
  }).overrideAttrs
    (old: {
      passthru = (old.passthru or { }) // {
        bazelCommonArgs = materializerCommonArgs;
      };
    })
