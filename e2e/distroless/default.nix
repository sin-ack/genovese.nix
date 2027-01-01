{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchFromGitHub {
    owner = "GoogleContainerTools";
    repo = "distroless";
    rev = "6e0856fa61503fea861c0dbd87278c1ccca3a51e";
    hash = "sha256-xur7L0Wom5gd334PnQ64cPADqVOB+DtODUtSFeOF4ZI=";
  };

  # Upstream pins Bazel 8.5.1, which lacks `bazel mod show_repo --output=streamed_jsonproto`;
  # Bazel 8.6.0 supports it while remaining compatible with the v24 lockfile.
  g = genovese.fromBazelVersion "8.6.0";

  target = "//base:base_root_amd64_debian13";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
g.lib.bazelBuild {
  name = "distroless-base-debian13";
  inherit pkgs src target;
  # rules_distroless's cacerts.sh runs uutils `mv` from `$($coreutils mktemp -d)`
  # (/tmp) into the Bazel execroot; under Bazel's linux-sandbox those are
  # separate mounts and uutils `mv` fails with ENOTSUP (os error 95) on the
  # cross-mount move.
  bazelBuildArgs = [
    "--strategy=Action=local"
    "--action_env=PATH"
    "--host_action_env=PATH"
  ];
  nativeBuildInputs = commonNativeBuildInputs ++ [ pkgs.python3 ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    materializers = [
      (g.contrib.materializers.rules_go { })
    ];
    repoHashes = {
      "aspect_bazel_lib++toolchains+bats_toolchains" =
        "sha256-Qmdch/8Q6HLL9HbeID63x79zy04KQZ17pON6SZ7AXrY=";
      "bazel_lib++toolchains+bats_toolchains" = "sha256-/mv/TJepdZCh0N9YgPT2JVWoUK8sV69pM4kfuQ0KoG4=";
      "gazelle++go_deps+com_github_spdx_tools_golang" =
        "sha256-zOXwaeDjr/9nkc0yOM1/U2MW7W+HVdG5DM29GhTZ5Jw=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "aspect_bazel_lib++toolchains+bsd_tar_linux_amd64" =
          "sha256-3Un/yiZIidRooiRq1uQQJ9PvI64l24nRG8EQnU3QG0g=";
        "aspect_bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-38Js8Lz1s00jLh4YaEV/uCS3S9zKjZXdyVosFiiYoNU=";
        "aspect_bazel_lib++toolchains+expand_template_linux_amd64" =
          "sha256-QqVU8p9ibke1vToHT37wgVDtctwgmBme7sSybgVzx04=";
        "aspect_bazel_lib++toolchains+jq_linux_amd64" =
          "sha256-Ptq2RrykVidxW//IsWnY2ADxl3fINXrKEvyAQ4IDVDk=";
        "aspect_bazel_lib++toolchains+zstd_linux_amd64" =
          "sha256-wkBXhXaBRMlBwwqFbxFjTuGS9L4/G9vQtSZGFa2ETIE=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-YE5nrj3iSTVdfidvmvLeW5gYtZJ3nDTOepAdrD0B1LY=";
        "bazel_lib++toolchains+zstd_linux_amd64" = "sha256-+u6BOH9b1zxGjI5QGjjA65E12VwOcUHYHueCmyUvVOI=";
        "rules_oci++oci+oci_regctl_linux_amd64" = "sha256-rgchvYghTgd6KzA9nKHSZH9gD7Dl1dTDrFLoixt8LKU=";
        "rules_python++python+python_3_11_x86_64-unknown-linux-gnu" =
          "sha256-avFiPR5awegXVRM5dJO7Jw5N0RMUgSL4yIlbBCr2jSI=";
      };
      aarch64-linux = {
        "aspect_bazel_lib++toolchains+bsd_tar_linux_arm64" =
          "sha256-A2fFH/nROKcpAYixA6b/pXyWp2NA1VAT6EI8n4x83FI=";
        "aspect_bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-46bPkR2hi9yjwzAnq6TQkfRfzrsBaMFd5BSiIJnrCEg=";
        "aspect_bazel_lib++toolchains+expand_template_linux_arm64" =
          "sha256-h/hX53rlGOrCTH9AaeWGpHyaSh9fHB4lhCxB8LJONPo=";
        "aspect_bazel_lib++toolchains+jq_linux_arm64" =
          "sha256-sG3ch85a54xlMgFEB7cUezMliYdQOejdMK6gECTayMc=";
        "aspect_bazel_lib++toolchains+zstd_linux_arm64" =
          "sha256-Pi3kiu/b0AB9eXUyP7IGaIv5IVvhbjkOhfFoyw+4WAc=";
        "bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-eW99rdLUUJBv5FgbZwUvoYeg1WeaBTxHy7/AtppZvm4=";
        "bazel_lib++toolchains+zstd_linux_arm64" = "sha256-muhWcVunKn6yd31+lfrFAN2qRzdeXvA4zCN1edDnPv0=";
        "rules_oci++oci+oci_regctl_linux_arm64" = "sha256-HFBxKm0hxSZ4Shq/8vlw8JdVPopvCCbE6skLGQVbCwg=";
        "rules_python++python+python_3_11_aarch64-unknown-linux-gnu" =
          "sha256-RHQ7PK0x5bcoJZWmaxI77fBU+SvKVrU4mz0u/XEk678=";
      };
    };
  };
}
