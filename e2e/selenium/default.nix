{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "SeleniumHQ";
    repo = "selenium";
    rev = "5e2b6414999af963505e3d98b86acb3a231312e9";
    hash = "sha256-iL/no7lhg2Tgrv/R+s+VPrHjjgfZItQHCmYL62HXTBE=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "selenium-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';

  g = (genovese.fromBazelversionFile "${upstreamSrc}/.bazelversion").configure {
    bazelCommonArgs = [ "--lockfile_mode=error" ];
    bazelBuildArgs = [
      "--execution_log_compact_file="
      "--manager=host"
    ];
  };

  target = "//java/src/org/openqa/selenium/grid:executable-grid";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
    pkgs.git
    pkgs.python3
  ];
in
g.lib.bazelBuild {
  name = "selenium-grid";
  inherit pkgs src target;
  bazelCommonArgs = [ "--//common:manager=host" ];
  bazelBuildArgs = [
    "--action_env=PATH"
    "--host_action_env=PATH"
  ];
  nativeBuildInputs = commonNativeBuildInputs;
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    maxAttempts = 15;
    nativeBuildInputs = commonNativeBuildInputs;

    # rules_python's pycache symlinks embed the workspace root, which changes
    # when vendoring directly from a Nix store path.
    bazelCommonArgs = [ "--repo_env=RULES_PYTHON_PYCACHE_DIR=/dev/null" ];

    materializers = [
      (g.contrib.materializers.rules_js { })
      (g.contrib.materializers.rules_rs { })
    ];
    repoHashes = {
      "aspect_rules_esbuild++esbuild+npm__esbuild_0.23.0" =
        "sha256-F3UOWPQ9Wgqp97Vz7QP1ikncentJfzkyUDRGlx01yss=";
      "llvm++llvm+llvm-project" = "sha256-gOBByfdZ6QE4//mn362zP3uP7qSOq4psP4DHHPICrgA=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "aspect_bazel_lib++toolchains+bsd_tar_linux_amd64" =
          "sha256-3Un/yiZIidRooiRq1uQQJ9PvI64l24nRG8EQnU3QG0g=";
        "aspect_bazel_lib++toolchains+copy_directory_linux_amd64" =
          "sha256-TmqXfgqNKO9eG2UacCmZNHrwD0YpsFieuTDiwovCyTE=";
        "aspect_bazel_lib++toolchains+copy_to_directory_linux_amd64" =
          "sha256-6LEof5mx8W8hK85ipDmj4fNTTX2MF7QmlHJVOIL8NIg=";
        "aspect_bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-38Js8Lz1s00jLh4YaEV/uCS3S9zKjZXdyVosFiiYoNU=";
        "aspect_rules_esbuild++esbuild+esbuild_linux-x64" =
          "sha256-1WKaGhnGBagrYnEpCJnx9IIpvY8fqrt5/csJ590xxMs=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-bE3nY3X4o/Ik70p9QqXCV31G46WNGoEUwIkgv+6I5BQ=";
        "bazel_lib++toolchains+spawn_binary_linux_amd64" =
          "sha256-8BeE8MXU/kxqp8Y38sMMryhF5owcZ4lynt0RValhipU=";
        "rules_nodejs++node+nodejs_linux_amd64" = "sha256-aNdoouRwO8QeYE81eHxfkyFVgSCLpA1mmN6R6/6/s3I=";
        "rules_python++python+python_3_10_20_x86_64-unknown-linux-gnu" =
          "sha256-8yg+4gk2ZtDyJtfCtbc+dU5/DhCnmWSSgnp9OBXtL8s=";
        "rules_rs++toolchains+rustc_linux_x86_64_1_98_1" =
          "sha256-HXsWu9F5hMh4XI/5kNm93iCH6+m8SX1nWqkJgpGPLmY=";
        "tar.bzl++toolchains+bsd_tar_toolchains_linux_amd64" =
          "sha256-TOYka7Zft9m/aL5ANjZf7MA1mPM8PiW94LsLkef7j00=";
        "yq.bzl++yq+yq_linux_amd64" = "sha256-9IDt/QUg6Poc/VjVcXDIwu2VE4YBri1WoYNqs2hcd1o=";
      };
      aarch64-linux = {
        "aspect_bazel_lib++toolchains+bsd_tar_linux_arm64" =
          "sha256-A2fFH/nROKcpAYixA6b/pXyWp2NA1VAT6EI8n4x83FI=";
        "aspect_bazel_lib++toolchains+copy_directory_linux_arm64" =
          "sha256-Wm9YImkKHOAGoDavFMFev2QnbPL5ORByodg1xCSEBlI=";
        "aspect_bazel_lib++toolchains+copy_to_directory_linux_arm64" =
          "sha256-Pz+/uQvo2LWQqgN6cVJHClbFibijLmFpFxD2Z1v2rqQ=";
        "aspect_bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-46bPkR2hi9yjwzAnq6TQkfRfzrsBaMFd5BSiIJnrCEg=";
        "aspect_rules_esbuild++esbuild+esbuild_linux-arm64" =
          "sha256-HLpCFujhHDODGyHSQDsK3r2/QHMlSD88otWBOKtLS68=";
        "bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-dZpnflPFLTpGMr4P1PqNk0cDaxCVWCmUHVeIEXWNqgQ=";
        "bazel_lib++toolchains+spawn_binary_linux_arm64" =
          "sha256-61z1uFqUvBvw2a2KGoZ5RYCyPp3BYsd7t5DoOndkXbI=";
        "rules_nodejs++node+nodejs_linux_arm64" = "sha256-YbosAJ+TIbRAaj+Lo0TKOaCyQOXO1N8QVJshWkv3sp8=";
        "rules_python++python+python_3_10_20_aarch64-unknown-linux-gnu" =
          "sha256-pofcIj35URLjfG8yH6SWTMMnK/Lf/FlALfugZVxnzJ0=";
        "rules_rs++toolchains+rustc_linux_aarch64_1_98_1" =
          "sha256-BO+679AwbL/RtOM0ed+3uSWAgdFEy6vJz/rAmNOqF74=";
        "tar.bzl++toolchains+bsd_tar_toolchains_linux_arm64" =
          "sha256-mOJOBaxMZPsj331o5QTHoElinVgiaC0kZptpvJeV8UQ=";
        "yq.bzl++yq+yq_linux_arm64" = "sha256-eDnDZM7MhMNPjzbK4pePgHSYaSSAzEsJe+iuRvJx6s0=";
      };
    };
  };
}
