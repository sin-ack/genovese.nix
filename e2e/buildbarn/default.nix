{
  pkgs,
  genovese,
}:
let
  src = pkgs.fetchFromGitHub {
    owner = "buildbarn";
    repo = "bb-remote-execution";
    rev = "1ff820109851fb37e821fc8a8d9d38a3779293c4";
    hash = "sha256-e7SyZtcnn/oKNOXSgDPECjDNa4HlASYGRDiTN9Xi9ck=";
  };

  # Re-instantiate genovese with the Bazel version pinned in upstream's .bazelversion.
  g = genovese.fromBazelversionFile "${src}/.bazelversion";

  # Pre-download all Go modules into a local GOPROXY FOD so gazelle's
  # go_repository rules can run offline without per-module repoHashes.
  goModCache = pkgs.stdenvNoCC.mkDerivation {
    name = "bb-remote-execution-gomodcache";
    inherit src;
    nativeBuildInputs = [
      pkgs.go
      pkgs.cacert
    ];
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = "sha256-QiLwmPEnYWrcRCLOqjmz7SqtU9IdMZEvFOdG0YvCfzs=";

    buildPhase = ''
      export HOME="$TMPDIR/home"
      export GOPATH="$TMPDIR/gopath"
      export GOMODCACHE="$TMPDIR/gomodcache"
      export GOCACHE="$TMPDIR/gocache"
      export GOPROXY="https://proxy.golang.org,direct"
      export GOSUMDB="off"
      mkdir -p "$HOME" "$GOPATH" "$GOMODCACHE" "$GOCACHE"
      go mod download all
    '';

    installPhase = ''
      mkdir -p "$out"
      cp -r "$GOMODCACHE/cache/download/." "$out/"
      find "$out" -name '*.lock' -delete
    '';
  };

  target = "//cmd/bb_worker:bb_worker";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ];
in
g.lib.bazelBuild {
  name = "bb-worker";
  inherit pkgs src target;
  meta.mainProgram = "bb_worker";
  nativeBuildInputs = commonNativeBuildInputs;
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    bazelCommonArgs = [
      "--repo_env=GOPROXY=file://${goModCache}"
    ];

    # rules_python's pycache symlinks embed the workspace root, which changes
    # when vendoring directly from a Nix store path.
    bazelCommonArgs = [ "--repo_env=RULES_PYTHON_PYCACHE_DIR=/dev/null" ];

    materializers = [
      (g.contrib.materializers.rules_go { })
      (g.contrib.materializers.rules_js { })
    ];

    perSystemRepoHashes = {
      x86_64-linux = {
        "aspect_bazel_lib++toolchains+bsd_tar_linux_amd64" =
          "sha256-3Un/yiZIidRooiRq1uQQJ9PvI64l24nRG8EQnU3QG0g=";
        "aspect_bazel_lib++toolchains+copy_directory_linux_amd64" =
          "sha256-TmqXfgqNKO9eG2UacCmZNHrwD0YpsFieuTDiwovCyTE=";
        "aspect_bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-38Js8Lz1s00jLh4YaEV/uCS3S9zKjZXdyVosFiiYoNU=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-WHJsoA6Ld+ccymp+xufJpNvJeeJB5JRSmlTZAIsoLL0=";
        "bazel_lib++toolchains+spawn_binary_linux_amd64" =
          "sha256-8BeE8MXU/kxqp8Y38sMMryhF5owcZ4lynt0RValhipU=";
        "protobuf++protoc+prebuilt_protoc.linux_x86_64" =
          "sha256-eU8BEtbYYzQQvFe7mbLTB5QiT51QOy4fhncMm60Y04Q=";
        "rules_nodejs++node+nodejs_linux_amd64" = "sha256-aNdoouRwO8QeYE81eHxfkyFVgSCLpA1mmN6R6/6/s3I=";
        "rules_python++python+python_3_11_x86_64-unknown-linux-gnu" =
          "sha256-cY9WzUPcpEI9RKbWy3421npsXaocaRvXW1C/HN5YSE0=";
        "tar.bzl++toolchains+bsd_tar_toolchains_linux_amd64" =
          "sha256-TOYka7Zft9m/aL5ANjZf7MA1mPM8PiW94LsLkef7j00=";
        "yq.bzl++yq+yq_linux_amd64" = "sha256-9IDt/QUg6Poc/VjVcXDIwu2VE4YBri1WoYNqs2hcd1o=";
      };
    };
  };
}
