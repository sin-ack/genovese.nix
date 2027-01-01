{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchgit {
    url = "https://gerrit.googlesource.com/gerrit";
    rev = "5c0f3766592ba6363c8d9d71508af9d95e7464b6";
    fetchSubmodules = true;
    hash = "sha256-BrPgow+joth94sLCYXHQjZQaY1wxK66ot79oZZTYrQ8=";
  };

  workspaceStatusCmd = pkgs.writeShellScript "gerrit-workspace-status" ''
    echo "STABLE_BUILD_GERRIT_LABEL 3.16.0-SNAPSHOT"
    echo "STABLE_BUILD_JGIT_LABEL unknown"
  '';

  g = (genovese.fromBazelversionFile "${src}/.bazelversion").configure {
    bazelCommonArgs = [ "--disk_cache=" ];
    bazelBuildArgs = [ "--workspace_status_command=${workspaceStatusCmd}" ];
    unhermeticNativeBuildInputs =
      pkgs: with pkgs; [
        zip
        unzip
      ];
  };

  target = "//:gerrit";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
    pkgs.git
    pkgs.python3
    pkgs.zip
    pkgs.unzip
  ];
in
g.lib.bazelBuild {
  name = "gerrit";
  inherit pkgs src target;
  nativeBuildInputs = commonNativeBuildInputs;
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    materializers = [
      (g.contrib.materializers.rules_go { })
      (g.contrib.materializers.rules_js { })
    ];
    repoHashes = {
      "aspect_rules_js++npm+ui_npm__highlightjs-ttcn3__1121797731" =
        "sha256-K645/YiBhbwaI0O+2U0BBIkcTw1zrff09SBs2+zsgJ8=";
      "aspect_rules_ts++typescript+npm_typescript" =
        "sha256-1n00Lp2JUr9DodUV5FIo9pODEeUN/GnyPdEG4tFJNRs=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "bazel_lib++toolchains+copy_directory_linux_amd64" =
          "sha256-gJze8HyjjoeGa6yjtnSJJbIATSL8hcJK/GqWnPTnsjA=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-bE3nY3X4o/Ik70p9QqXCV31G46WNGoEUwIkgv+6I5BQ=";
        "protobuf++protoc+prebuilt_protoc.linux_x86_64" =
          "sha256-eU8BEtbYYzQQvFe7mbLTB5QiT51QOy4fhncMm60Y04Q=";
        "rules_nodejs++node+nodejs_linux_amd64" = "sha256-2z7E55ZiDgj5+1wSBw6dz3TwuhLVnjiAOKP3nLxiEM8=";
        "tar.bzl++toolchains+bsd_tar_toolchains_linux_amd64" =
          "sha256-TOYka7Zft9m/aL5ANjZf7MA1mPM8PiW94LsLkef7j00=";
        "yq.bzl++yq+yq_linux_amd64" = "sha256-9IDt/QUg6Poc/VjVcXDIwu2VE4YBri1WoYNqs2hcd1o=";
      };
      aarch64-linux = {
        "bazel_lib++toolchains+copy_directory_linux_arm64" =
          "sha256-mC+9RGafJvTUhiisUWv8xRKwfOx9XE+/2PaL6y3BIl8=";
        "bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-dZpnflPFLTpGMr4P1PqNk0cDaxCVWCmUHVeIEXWNqgQ=";
        "protobuf++protoc+prebuilt_protoc.linux_aarch_64" =
          "sha256-DXMkwb/oeYCgTgUou3OW3G+CoPnN0UnTy3KyAGvN1Hg=";
        "rules_nodejs++node+nodejs_linux_arm64" = "sha256-6m4+o/j5bB2EJRBhj9IZI82UWWWSB3moF/5LbcRTPnA=";
        "tar.bzl++toolchains+bsd_tar_toolchains_linux_arm64" =
          "sha256-mOJOBaxMZPsj331o5QTHoElinVgiaC0kZptpvJeV8UQ=";
        "yq.bzl++yq+yq_linux_arm64" = "sha256-eDnDZM7MhMNPjzbK4pePgHSYaSSAzEsJe+iuRvJx6s0=";
      };
    };
  };
}
