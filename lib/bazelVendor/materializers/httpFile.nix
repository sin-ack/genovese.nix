# Materializer for the Bazel built-in `http_file` rule.
{ lib }:
let

  repositoryCacheEntry =
    {
      drv,
      canonicalId,
    }:
    if canonicalId != "" then { inherit drv canonicalId; } else drv;

  # NOTE: Keep this implementation's semantics in sync with `http_file` in
  #       `@bazel_tools//tools/build_defs/repo:http.bzl`.
  materializeHttpFile =
    {
      pkgs,
      canonicalName,
      fileDrv,
      canonicalId,
      downloadedFilePath ? "downloaded",
      executable ? false,
    }:
    let
      buildContent = ''
        package(default_visibility = ["//visibility:public"])

        exports_files([${builtins.toJSON downloadedFilePath}])

        filegroup(
            name = "file",
            srcs = [${builtins.toJSON downloadedFilePath}],
        )
      '';
      workspaceContent = ''
        workspace(name = ${builtins.toJSON canonicalName})
      '';
      repositoryContents =
        pkgs.runCommand "bzlmod-http-file-${lib.strings.sanitizeDerivationName canonicalName}" { }
          ''
            mkdir -p "$out/file"
            mkdir -p "$(dirname "$out/file/${downloadedFilePath}")"
            cp --no-preserve=mode "${fileDrv}" "$out/file/${downloadedFilePath}"
            ${lib.optionalString executable ''chmod +x "$out/file/${downloadedFilePath}"''}
            cp "${builtins.toFile "WORKSPACE" workspaceContent}" "$out/WORKSPACE"
            cp "${builtins.toFile "BUILD" buildContent}" "$out/file/BUILD"
          '';
    in
    {
      needsBazelVendor = false;
      inherit repositoryContents;
      repositoryCacheFiles = [
        (repositoryCacheEntry {
          drv = fileDrv;
          inherit canonicalId;
        })
      ];
    };
in
{
  matchers = [
    {
      label = "@@bazel_tools//tools/build_defs/repo:http.bzl";
      rule = "http_file";
    }
  ];

  materializer = materializeHttpFile;

  materialize =
    {
      pkgs,
      fetchurl,
      canonicalName,
      getBoolAttr,
      getStringAttr,
      getStringListAttr,
      getStringDictEntries,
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
      downloadedFilePath =
        let
          p = getStringAttr "downloaded_file_path";
        in
        if p != "" then p else "downloaded";
      executable = getBoolAttr "executable" false;
      canMaterializePurely = urls != [ ] && integrity != null && netrc == "" && authPatterns == [ ];
    in
    if canMaterializePurely then
      materializeHttpFile {
        inherit
          pkgs
          canonicalName
          downloadedFilePath
          executable
          canonicalId
          ;
        fileDrv = fetchurl {
          inherit urls;
          hash = integrity;
        };
      }
    else
      {
        needsBazelVendor = true;
        repositoryContents = null;
        repositoryCacheFiles = lib.optional (urls != [ ] && integrity != null) (repositoryCacheEntry {
          inherit canonicalId;
          drv = fetchurl {
            inherit urls;
            hash = integrity;
          };
        });
      };
}
