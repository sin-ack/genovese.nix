# Materializers for `rules_go` (and `gazelle` Go dependencies).
#
# - `go_download_sdk_rule`: Pre-warms Bazel's repository cache with the Go SDK
#   tarball for the target/host platform so `bazel vendor` can set up the SDK
#   offline without needing `perSystemRepoHashes` entries.
# - `goModCacheHash` (optional): When provided, pre-downloads all Go modules
#   into a local GOPROXY FOD (`go mod download all`) and passes
#   `--repo_env=GOPROXY=file://...` to `bazelVendor` so `gazelle`'s
#   `go_repository` rules can run offline without per-module `repoHashes`.
{ lib }:
{
  # Hash of the local GOPROXY cache FOD produced by `go mod download all`.
  goModCacheHash ? null,
  # Subdirectory within `src` containing `go.mod` / `go.sum`.
  goModSubdir ? ".",
  # Optional Go package override (defaults to `pkgs.go`).
  go ? null,
}:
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
  goModCache = {
    matchers = [ ];
    bazelCommonArgs =
      {
        pkgs,
        src,
      }:
      let
        goPkg = if go != null then go else pkgs.go;
        cacheDrv = pkgs.stdenvNoCC.mkDerivation {
          name = "genovese-go-mod-cache";
          inherit src;
          nativeBuildInputs = [
            goPkg
            pkgs.cacert
          ];
          outputHashMode = "recursive";
          outputHashAlgo = "sha256";
          outputHash = goModCacheHash;

          buildPhase = ''
            export HOME="$TMPDIR/home"
            export GOPATH="$TMPDIR/gopath"
            export GOMODCACHE="$TMPDIR/gomodcache"
            export GOCACHE="$TMPDIR/gocache"
            export GOPROXY="https://proxy.golang.org,direct"
            export GOSUMDB="off"
            mkdir -p "$HOME" "$GOPATH" "$GOMODCACHE" "$GOCACHE"
            (cd ${lib.escapeShellArg goModSubdir} && go mod download all)
          '';

          installPhase = ''
            mkdir -p "$out"
            cp -r "$GOMODCACHE/cache/download/." "$out/"
            find "$out" -name '*.lock' -delete
          '';
        };
      in
      [
        "--repo_env=GOPROXY=file://${cacheDrv},https://proxy.golang.org,direct"
      ];
  };
in
[
  goDownloadSdk
]
++ lib.optional (goModCacheHash != null) goModCache
