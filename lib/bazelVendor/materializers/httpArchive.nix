# Materializer for the Bazel built-in `http_archive` rule.
{ lib }:
let

  pureNixArchiveTypes = [
    "aar"
    "jar"
    "nupkg"
    "tar"
    "tar.bz2"
    "tar.gz"
    "tar.xz"
    "tar.zst"
    "tbz"
    "tbz2"
    "tgz"
    "txz"
    "tzst"
    "war"
    "whl"
    "zip"
  ];

  inferArchiveType =
    typeAttr: urls:
    let
      givenType = lib.toLower (lib.removePrefix "." typeAttr);

      cleanUrl =
        if urls == [ ] then
          ""
        else
          lib.toLower (lib.head (lib.splitString "#" (lib.head (lib.splitString "?" (lib.head urls)))));
    in
    if givenType != "" then
      givenType
    else
      lib.findFirst (ext: lib.hasSuffix ".${ext}" cleanUrl) "" pureNixArchiveTypes;

  # NOTE: Keep this implementation's semantics in sync with `http_archive` in
  #       `@bazel_tools//tools/build_defs/repo:http.bzl`.
  materializeHttpArchive =
    {
      pkgs,
      canonicalName,
      archiveDrv,
      archiveType ? "",
      stripPrefix ? "",
      stripComponents ? 0,
      addPrefix ? "",
      buildFileDrv ? null,
      # List of { path, drv } for overlaying remote files.
      remoteFiles ? [ ],
      # List of derivations for patches to apply.
      remotePatches ? [ ],
      remotePatchStrip ? 0,
      remoteModuleFileDrv ? null,
      # List of paths/derivations for local patches to apply (after remote
      # patches).
      localPatches ? [ ],
      patchStrip ? 0,
      patchArgs ? [ ],
      patchTool ? null,
      # List of { path, pathSrc } for files to overlay on top.
      localFiles ? [ ],
    }:
    let
      resolvedArchiveType = inferArchiveType archiveType (archiveDrv.urls or [ (toString archiveDrv) ]);
      isZip = lib.elem resolvedArchiveType [
        "zip"
        "jar"
        "war"
        "aar"
        "nupkg"
        "whl"
      ];

      unpackTools = {
        "zip" = [ pkgs.pkgsBuildBuild.unzip ];
        "jar" = [ pkgs.pkgsBuildBuild.unzip ];
        "war" = [ pkgs.pkgsBuildBuild.unzip ];
        "aar" = [ pkgs.pkgsBuildBuild.unzip ];
        "nupkg" = [ pkgs.pkgsBuildBuild.unzip ];
        "whl" = [ pkgs.pkgsBuildBuild.unzip ];
        "tar" = [ pkgs.pkgsBuildBuild.gnutar ];
        "tar.gz" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.gzip
        ];
        "tgz" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.gzip
        ];
        "tar.xz" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.xz
        ];
        "txz" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.xz
        ];
        "tar.bz2" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.bzip2
        ];
        "tbz" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.bzip2
        ];
        "tbz2" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.bzip2
        ];
        "tar.zst" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.zstd
        ];
        "tzst" = [
          pkgs.pkgsBuildBuild.gnutar
          pkgs.pkgsBuildBuild.zstd
        ];
      };

      tarDecompressFlags = {
        "tar.gz" = "-z";
        "tgz" = "-z";
        "tar.xz" = "-J";
        "txz" = "-J";
        "tar.bz2" = "-j";
        "tbz" = "-j";
        "tbz2" = "-j";
        "tar.zst" = "-I ${lib.getExe pkgs.pkgsBuildBuild.zstd}";
        "tzst" = "-I ${lib.getExe pkgs.pkgsBuildBuild.zstd}";
      };

      cleanStripPrefix = lib.removeSuffix "/" (lib.removePrefix "/" stripPrefix);
      cleanAddPrefix = lib.removeSuffix "/" (lib.removePrefix "/" addPrefix);
      effectivePatchArgs = [ "-p${toString patchStrip}" ] ++ patchArgs;

      needPatch = remotePatches != [ ] || localPatches != [ ];
      # FIXME: Any non-"-p" argument also triggers a fallback to a system patch.
      useBuiltinPatchSemantics = patchTool == null;
      effectivePatchTool =
        if patchTool != null then patchTool else (lib.getExe pkgs.pkgsBuildBuild.patch);

      repositoryContents = pkgs.stdenvNoCC.mkDerivation {
        name = "bzlmod-http-archive-${lib.strings.sanitizeDerivationName canonicalName}";

        nativeBuildInputs = unpackTools.${resolvedArchiveType} or [ ];

        phases = [ "installPhase" ];
        installPhase = ''
          runHook preInstall

          extractDir="$TMPDIR/extract"
          mkdir -p "$extractDir"
        ''
        + (
          if isZip then
            ''
              rc=0
              unzip -q "${archiveDrv}" -d "$extractDir" || rc=$?
              if (( rc != 0 && rc != 1 )); then
                exit "$rc"
              fi
            ''
          else
            ''
              tar --no-same-owner \
                ${tarDecompressFlags.${resolvedArchiveType} or ""} \
                ${lib.optionalString (stripComponents > 0) "--strip-components=${toString stripComponents}"} \
                -xf "${archiveDrv}" \
                -C "$extractDir"
            ''
        )
        + ''
          chmod -R u+w "$extractDir"

          destDir="$out${lib.optionalString (cleanAddPrefix != "") "/${cleanAddPrefix}"}"
          mkdir -p "$destDir"

          if [[ -n "${cleanStripPrefix}" ]]; then
            if ! [[ -d "$extractDir/${cleanStripPrefix}" ]]; then
              echo "Archive for @@${canonicalName} does not have directory '${cleanStripPrefix}' specified for strip_prefix" >&2
              exit 1
            fi
            cp -a "$extractDir/${cleanStripPrefix}/." "$destDir/"
          else
            cp -a "$extractDir/." "$destDir/"
          fi
        ''
        + (lib.optionalString (buildFileDrv != null) ''
          rm -f "$out/BUILD.bazel"
          cp --no-preserve=mode "${buildFileDrv}" "$out/BUILD.bazel"
        '')
        + (lib.concatMapStrings (f: ''
          mkdir -p "$(dirname "$out/${f.path}")"
          rm -f "$out/${f.path}"
          cp --no-preserve=mode "${f.drv}" "$out/${f.path}"
          chmod +x "$out/${f.path}"
        '') remoteFiles)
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
                } { print }' "$patchFile" | command ${effectivePatchTool} "$@"
              }
            ''
          else
            ''
              patch() {
                local patchFile="$1"
                shift

                command ${effectivePatchTool} "$@" < "$patchFile"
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
        + (lib.optionalString (remotePatches != [ ]) ''
          (
            cd "$out"
            for patchFile in ${lib.escapeShellArgs remotePatches}; do
              applyPatch "$patchFile" -p${toString remotePatchStrip}
            done
          )
        '')
        + (lib.optionalString (remoteModuleFileDrv != null) ''
          rm -f "$out/MODULE.bazel"
          cp --no-preserve=mode "${remoteModuleFileDrv}" "$out/MODULE.bazel"
        '')
        + (lib.optionalString (localPatches != [ ]) ''
          (
            cd "$out"
            for patchFile in ${lib.escapeShellArgs localPatches}; do
              applyPatch "$patchFile" ${lib.escapeShellArgs effectivePatchArgs}
            done
          )
        '')
        + (lib.concatMapStrings (f: ''
          mkdir -p "$(dirname "$out/${f.path}")"
          rm -f "$out/${f.path}"
          cp "${f.pathSrc}" "$out/${f.path}"
          chmod u+w "$out/${f.path}"
        '') localFiles)
        + ''
          if [[ ! -e "$out/MODULE.bazel" && ! -e "$out/REPO.bazel" && ! -e "$out/WORKSPACE" && ! -e "$out/WORKSPACE.bazel" ]]; then
            touch "$out/REPO.bazel"
          fi

          runHook postInstall
        '';
      };
    in
    {
      needsBazelVendor = false;
      inherit repositoryContents;
      repositoryCacheFiles = [ ];
    };
in
{
  matchers = [
    {
      label = "@@bazel_tools//tools/build_defs/repo:http.bzl";
      rule = "http_archive";
    }
  ];

  materializer = materializeHttpArchive;

  materialize =
    {
      pkgs,
      src,
      fetchurl,
      canonicalName,
      getStringAttr,
      getIntAttr,
      getStringListAttr,
      getStringDictEntries,
      getStringListDictEntries,
      getLabelDictEntries,
      labelToLocalPath,
      ...
    }:
    let
      urls =
        let
          u = getStringAttr "url";
          us = getStringListAttr "urls";
        in
        (lib.optional (u != "") u) ++ us;

      integrity =
        let
          i = getStringAttr "integrity";
          s = getStringAttr "sha256";
        in
        if i != "" then
          i
        else if s != "" then
          builtins.convertHash {
            hash = s;
            hashAlgo = "sha256";
            toHashFormat = "sri";
          }
        else
          null;

      canonicalId = getStringAttr "canonical_id";
      netrc = getStringAttr "netrc";
      authPatterns = getStringDictEntries "auth_patterns";
      archiveType = inferArchiveType (getStringAttr "type") urls;
      stripPrefix = getStringAttr "strip_prefix";
      stripComponents = getIntAttr "strip_components" 0;
      addPrefix = getStringAttr "add_prefix";

      buildFileLabel = getStringAttr "build_file";
      buildFileContent = getStringAttr "build_file_content";

      remoteFileUrlsEntries = getStringListDictEntries "remote_file_urls";
      remoteFileIntegrityMap = lib.listToAttrs (
        lib.map (e: lib.nameValuePair e.key e.value) (getStringDictEntries "remote_file_integrity")
      );
      remoteFilesHaveIntegrity = lib.all (
        e: (remoteFileIntegrityMap.${e.key} or "") != ""
      ) remoteFileUrlsEntries;
      remoteFiles = lib.concatMap (
        e:
        let
          h = remoteFileIntegrityMap.${e.key} or "";
        in
        if h != "" then
          [
            {
              path = e.key;
              drv = fetchurl {
                urls = e.value;
                hash = h;
              };
            }
          ]
        else
          [ ]
      ) remoteFileUrlsEntries;

      remotePatchEntries = getStringDictEntries "remote_patches";
      remotePatchesHaveIntegrity = lib.all (e: (e.value or "") != "") remotePatchEntries;
      remotePatches = lib.concatMap (
        e:
        if (e.value or "") != "" then
          [
            (fetchurl {
              url = e.key;
              hash = e.value;
            })
          ]
        else
          [ ]
      ) remotePatchEntries;
      remotePatchStrip = getIntAttr "remote_patch_strip" 0;

      remoteModuleFileUrls = getStringListAttr "remote_module_file_urls";
      remoteModuleFileIntegrity = getStringAttr "remote_module_file_integrity";
      remoteModuleFileOk = remoteModuleFileUrls == [ ] || remoteModuleFileIntegrity != "";
      remoteModuleFileDrv =
        if remoteModuleFileUrls != [ ] && remoteModuleFileIntegrity != "" then
          fetchurl {
            urls = remoteModuleFileUrls;
            hash = remoteModuleFileIntegrity;
          }
        else
          null;

      patchLabels = getStringListAttr "patches";
      patchStrip = getIntAttr "patch_strip" 0;
      patchArgs = getStringListAttr "patch_args";
      patchCmds = getStringListAttr "patch_cmds";
      patchTool = getStringAttr "patch_tool";

      localFileEntries = getLabelDictEntries "files";

      # Let's see whether our implementation can support these args...
      localPatchesResolved = lib.map labelToLocalPath patchLabels;
      allLocalPatchesOk = lib.all (p: p != null) localPatchesResolved;
      buildFileResolved = if buildFileLabel != "" then labelToLocalPath buildFileLabel else "";
      buildFileOk = buildFileLabel == "" || buildFileResolved != null;
      localFilesResolved = lib.map (e: {
        path = e.key;
        rel = labelToLocalPath e.value;
      }) localFileEntries;
      allLocalFilesOk = lib.all (e: e.rel != null) localFilesResolved;

      isZip = lib.elem archiveType [
        "zip"
        "jar"
        "war"
        "aar"
        "nupkg"
        "whl"
      ];

      canMaterializePurely =
        urls != [ ]
        && integrity != null
        # TODO: Support netrc
        && netrc == ""
        # TODO: Support auth_patterns
        && authPatterns == [ ]
        # TODO: Support patch_cmds (using nativeBuildInputs)
        && patchCmds == [ ]
        # TODO: Support patch_tool (using nativeBuildInputs)
        && patchTool == ""
        && lib.elem archiveType pureNixArchiveTypes
        && !(isZip && stripComponents > 0)
        && remoteFilesHaveIntegrity
        && remotePatchesHaveIntegrity
        && remoteModuleFileOk
        && allLocalPatchesOk
        && buildFileOk
        && allLocalFilesOk;

      archiveDrv =
        if urls != [ ] && integrity != null then
          fetchurl {
            inherit urls;
            hash = integrity;
          }
        else
          null;

      cacheEntry =
        drv:
        if canonicalId != "" then
          {
            inherit drv canonicalId;
          }
        else
          drv;

      repositoryCacheFiles =
        (lib.optional (archiveDrv != null) (cacheEntry archiveDrv))
        ++ (lib.map (f: cacheEntry f.drv) remoteFiles)
        ++ (lib.map cacheEntry remotePatches)
        ++ (lib.optional (remoteModuleFileDrv != null) remoteModuleFileDrv);
    in
    if canMaterializePurely then
      let
        materialization = materializeHttpArchive {
          inherit
            pkgs
            canonicalName
            archiveDrv
            archiveType
            stripPrefix
            stripComponents
            addPrefix
            remoteFiles
            remotePatches
            remotePatchStrip
            remoteModuleFileDrv
            patchStrip
            patchArgs
            ;

          buildFileDrv =
            if buildFileContent != "" then
              builtins.toFile "BUILD.bazel" buildFileContent
            else if buildFileLabel != "" then
              "${src}/${buildFileResolved}"
            else
              null;

          localPatches = lib.map (subPath: "${src}/${subPath}") localPatchesResolved;
          localFiles = lib.map (entry: {
            inherit (entry) path;
            pathSrc = "${src}/${entry.rel}";
          }) localFilesResolved;
        };
      in
      (
        materialization
        // {
          repositoryCacheFiles = materialization.repositoryCacheFiles ++ repositoryCacheFiles;
        }
      )
    else
      {
        needsBazelVendor = true;
        repositoryContents = null;
        inherit repositoryCacheFiles;
      };
}
