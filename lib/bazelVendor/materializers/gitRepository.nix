{
  pkgs,
  nativeBuildInputs,
  fileSource,
  gitOverrideHashes,
}:
let
  inherit (pkgs) lib;

  materializeGitRepository =
    {
      remote,
      commit,
      initSubmodules,
      recursiveInitSubmodules,
      ...
    }@args:
    let
      gitOverrideHash = gitOverrideHashes."${remote}@${commit}" or null;
      sparseCheckout = args.sparseCheckout or [ ];

      source =
        if gitOverrideHash != null then
          pkgs.fetchgit {
            url = remote;
            rev = commit;
            outputHash = gitOverrideHash;
            fetchSubmodules = initSubmodules || recursiveInitSubmodules;
            leaveDotGit = false;
            inherit sparseCheckout;
            nonConeMode = sparseCheckout != [ ];
          }
        else
          let
            source = fetchGit {
              url = remote;
              rev = commit;
              allRefs = true;
              submodules = initSubmodules || recursiveInitSubmodules;
            };
          in
          if (args ? sparseCheckout) && args.sparseCheckout != null && args.sparseCheckout != [ ] then
            builtins.warn ''
              Git source specifies sparseCheckout but `gitOverrideHash` doesn't exist for:

                  "${remote}@${commit}"

              Sparse checkout was not applied.  Please see the documentation for
              `bazelVendor.gitOverrideHashes` on how to fix this.
            '' source
          else
            source;

      addPrefix = args.addPrefix or ".";
      stripPrefix = args.stripPrefix or ".";

      remotePatches = lib.map fileSource (args.remotePatches or [ ]);
      patches = lib.map fileSource (args.patches or [ ]);
      # Bazel's `utils.bzl` prepends `-p<patch_strip>` and falls back to native
      # `ctx.patch` when `patch_args` is empty, and native patch treats no
      # strip argument the same as `-p0`.  GNU `patch` instead strips all
      # directory components when no `-p` flag is given.  Always prepend
      # `-p<patchStrip or 0>` (instead of append, so later `-pN` flags in
      # `patchArgs` still take precedence, matching `utils.bzl`).
      patchArgs = [ "-p${toString (args.patchStrip or 0)}" ] ++ (args.patchArgs or [ ]);
      patchCmds = args.patchCmds or [ ];
      patchTool = args.patchTool or (lib.getExe pkgs.pkgsBuildBuild.patch);

      needPatch = remotePatches != [ ] || patches != [ ];
      # FIXME: Any non-"-p" argument also triggers a fallback to a system patch.
      useBuiltinPatchSemantics = !(args ? patchTool);

      processedSource = pkgs.stdenvNoCC.mkDerivation {
        # FIXME: Obtain module name here
        name = "bzlmod-stage1-source";
        src = source;

        inherit nativeBuildInputs;

        phases = [
          "unpackPhase"
          "installPhase"
        ];
        installPhase = ''
          runHook preInstall

          mkdir -p "$out/${addPrefix}"
          cp -a --no-preserve=mode "$src/${stripPrefix}/." "$out/${addPrefix}"

        ''
        + (
          if args ? buildFile then
            let
              source = fileSource args.buildFile;
            in
            ''
              cp ${source} "$out/BUILD.bazel"
            ''
          else
            ""
        )
        + (
          if useBuiltinPatchSemantics then
            ''
              patch() {
                local patchFile="$1"
                shift

                # Bazel's built-in Java PatchUtil (java-diff-utils) computes the
                # insertion index for zero-context hunks (`@@ -N,0 +M,K @@`, N > 0)
                # as 0-indexed `N - 1` (inserting before line N), whereas GNU patch
                # inserts after line N.  Adjust the hunk header so GNU patch matches
                # Bazel's native patch semantics.
                awk '/^@@ -[1-9][0-9]*,0 \+/ {
                  split($2, a, ",")
                  n = substr(a[1], 2) + 0
                  $2 = "-" (n - 1) ",0"
                } { print }' "$patchFile" | command ${patchTool} "$@"
              }
            ''
          else
            ''
              patch() {
                local patchFile="$1"
                shift

                command ${patchTool} "$@" < "$patchFile"
              }
            ''
        )
        + (lib.optionalString needPatch ''
          applyPatch() {
            local patchFile="$1"
            shift

            if patch "$patchFile" --dry-run --no-backup-if-mismatch "$@" >/dev/null 2>&1; then
              patch "$patchFile" --no-backup-if-mismatch "$@"
            else
              # Bazel's built-in PatchUtil does not anchor asymmetric-context hunks
              # (where prefix_context > suffix_context) to EOF, whereas GNU patch
              # requires fuzz >= (prefix_context - suffix_context) to match them.
              patch "$patchFile" --no-backup-if-mismatch --fuzz=3 "$@"
            fi
          }
        '')
        + ''

          cd "$out"

          for patch in ${lib.escapeShellArgs remotePatches}; do
            applyPatch "$patch" -p${toString (args.remotePatchStrip or 0)}
          done
          for patch in ${lib.escapeShellArgs patches}; do
            applyPatch "$patch" ${lib.escapeShellArgs patchArgs}
          done
          for cmd in ${lib.escapeShellArgs patchCmds}; do
            eval "$cmd"
          done

          hasMarkerFile=false
          for file in MODULE.bazel REPO.bazel WORKSPACE WORKSPACE.bazel; do
            if [[ -e "$out/$file" ]]; then
              hasMarkerFile=true
            fi
          done

          if ! $hasMarkerFile; then
            touch "$out/REPO.bazel"
          fi

          runHook postInstall
        '';
      };
    in
    {
      needsBazelVendor = false;
      repositoryContents = processedSource;
      repositoryCacheFiles = [ ];
    };
in
{
  matchers = [
    {
      label = "@@bazel_tools//tools/build_defs/repo:git.bzl";
      rule = "git_repository";
    }
  ];

  materializer = materializeGitRepository;
  materialize =
    {
      canonicalName,
      getBoolAttr,
      getIntAttr,
      getStringAttr,
      getStringListAttr,
      getStringDictEntries,
      ...
    }:
    let
      remote = getStringAttr "remote";
      commit = getStringAttr "commit";
      initSubmodules = getBoolAttr "init_submodules" false;
      recursiveInitSubmodules = getBoolAttr "recursive_init_submodules" false;
      stripPrefix = getStringAttr "strip_prefix";
      addPrefix = getStringAttr "add_prefix";
      buildFileLabel = getStringAttr "build_file";
      buildFileContent = getStringAttr "build_file_content";
      patchStrip = getIntAttr "patch_strip" null;
      patchArgs = getStringListAttr "patch_args";
      patchCmds = getStringListAttr "patch_cmds";
      patchTool = getStringAttr "patch_tool";
      patchLabels = getStringListAttr "patches";
      remotePatchEntries = getStringDictEntries "remote_patches";
      remotePatchStrip = getIntAttr "remote_patch_strip" 0;
      sparseCheckout = getStringListAttr "sparse_checkout_patterns";
    in
    if commit == "" then
      throw "Repo @@${canonicalName} is a git_repository without a pinned `commit` attribute.  genovese.nix requires `commit` pins."
    else
      materializeGitRepository (
        {
          inherit
            remote
            commit
            initSubmodules
            recursiveInitSubmodules
            patchArgs
            patchCmds
            remotePatchStrip
            ;
          patches = lib.map (p: {
            type = "local";
            label = p;
          }) patchLabels;
          remotePatches = lib.map (e: {
            type = "remote";
            urls = [ e.key ];
            hash = e.value;
          }) remotePatchEntries;
        }
        // lib.optionalAttrs (stripPrefix != "") { inherit stripPrefix; }
        // lib.optionalAttrs (addPrefix != "") { inherit addPrefix; }
        // lib.optionalAttrs (patchTool != "") { inherit patchTool; }
        // lib.optionalAttrs (patchStrip != null) { inherit patchStrip; }
        // lib.optionalAttrs (sparseCheckout != [ ]) { inherit sparseCheckout; }
        // lib.optionalAttrs (buildFileContent != "") {
          buildFile = {
            type = "inline";
            content = buildFileContent;
          };
        }
        // lib.optionalAttrs (buildFileContent == "" && buildFileLabel != "") {
          buildFile = {
            type = "local";
            label = buildFileLabel;
          };
        }
      );
}
