# Materializer for the Bazel built-in `http_jar` rule.
{ lib }:
let

  repositoryCacheEntry =
    {
      drv,
      canonicalId,
    }:
    if canonicalId != "" then { inherit drv canonicalId; } else drv;

  # NOTE: Keep this implementation's semantics in sync with `http_jar` in
  #       `@bazel_tools//tools/build_defs/repo:http.bzl`.
  materializeHttpJar =
    {
      pkgs,
      canonicalName,
      canonicalId,
      jarDrv,
      downloadedFileName ? "downloaded.jar",
    }:
    let
      buildContent = ''
        load("@rules_java//java:java_import.bzl", "java_import")

        package(default_visibility = ["//visibility:public"])

        java_import(
          name = 'jar',
          jars = [${builtins.toJSON downloadedFileName}],
          visibility = ['//visibility:public'],
        )

        filegroup(
          name = 'file',
          srcs = [${builtins.toJSON downloadedFileName}],
          visibility = ['//visibility:public'],
        )
      '';
      workspaceContent = ''
        workspace(name = ${builtins.toJSON canonicalName})
      '';
      repositoryContents =
        pkgs.runCommand "bzlmod-http-jar-${lib.strings.sanitizeDerivationName canonicalName}" { }
          ''
            mkdir -p "$out/jar"
            cp --no-preserve=mode "${jarDrv}" "$out/jar/${downloadedFileName}"
            cp "${builtins.toFile "WORKSPACE" workspaceContent}" "$out/WORKSPACE"
            cp "${builtins.toFile "BUILD" buildContent}" "$out/jar/BUILD"
          '';
    in
    {
      needsBazelVendor = false;
      inherit repositoryContents;
      repositoryCacheFiles = [
        (repositoryCacheEntry {
          drv = jarDrv;
          inherit canonicalId;
        })
      ];
    };
in
{
  matchers = [
    {
      label = "@@bazel_tools//tools/build_defs/repo:http.bzl";
      rule = "http_jar";
    }
  ];

  materializer = materializeHttpJar;

  materialize =
    {
      pkgs,
      fetchurl,
      canonicalName,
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
      downloadedFileName =
        let
          p = getStringAttr "downloaded_file_name";
        in
        if p != "" then p else "downloaded.jar";
      canMaterializePurely = urls != [ ] && integrity != null && netrc == "" && authPatterns == [ ];
    in
    if canMaterializePurely then
      materializeHttpJar {
        inherit
          pkgs
          canonicalName
          downloadedFileName
          canonicalId
          ;
        jarDrv = fetchurl {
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
