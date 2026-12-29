# Materializers for `rules_go` (and `gazelle` Go dependencies).
#
# - `go_download_sdk_rule`: Pre-warms Bazel's repository cache with the Go SDK
#   tarball for the target/host platform so `bazel vendor` can set up the SDK
#   offline without needing `perSystemRepoHashes` entries.
{ lib }:
{ }:
let
  goDownloadSdk = {
    matchers = [
      {
        label = "@@rules_go+//go/private:sdk.bzl";
        rule = "go_download_sdk_rule";
      }
    ];

    materialize =
      {
        pkgs,
        fetchurl,
        getStringAttr,
        getStringListAttr,
        getStringListDictEntries,
        ...
      }:
      let
        inherit (pkgs.stdenv) buildPlatform;
        hostGoos =
          if buildPlatform.isLinux then
            "linux"
          else if buildPlatform.isDarwin then
            "darwin"
          else
            "";
        hostGoarch =
          if buildPlatform.isx86_64 then
            "amd64"
          else if buildPlatform.isAarch64 then
            "arm64"
          else
            "";

        goosAttr = getStringAttr "goos";
        goarchAttr = getStringAttr "goarch";
        goos = if goosAttr != "" then goosAttr else hostGoos;
        goarch = if goarchAttr != "" then goarchAttr else hostGoarch;
        key = "${goos}_${goarch}";

        sdkEntry = lib.findFirst (e: e.key == key) null (getStringListDictEntries "sdks");
        urlTemplates =
          let
            u = getStringListAttr "urls";
          in
          if u != [ ] then u else [ "https://dl.google.com/go/{}" ];

        sdkDrv =
          if sdkEntry != null && builtins.length sdkEntry.value >= 2 then
            let
              filename = builtins.elemAt sdkEntry.value 0;
              sha256 = builtins.elemAt sdkEntry.value 1;
            in
            if filename != "" && sha256 != "" then
              fetchurl {
                urls = lib.map (tmpl: lib.replaceStrings [ "{}" ] [ filename ] tmpl) urlTemplates;
                hash = builtins.convertHash {
                  hash = sha256;
                  hashAlgo = "sha256";
                  toHashFormat = "sri";
                };
              }
            else
              null
          else
            null;
      in
      {
        needsBazelVendor = true;
        repositoryContents = null;
        repositoryCacheFiles = lib.optional (sdkDrv != null) sdkDrv;
      };
  };
in
[
  goDownloadSdk
]
