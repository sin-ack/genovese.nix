{
  pkgs,
  genovese,
}:
let
  src = pkgs.fetchFromGitHub {
    owner = "buildbuddy-io";
    repo = "buildbuddy";
    rev = "1d0bce777e741f1c1929cf630b90dff286c00d81";
    hash = "sha256-a6B4BOAlwYdglGBH27DHSJqzJVdNl8z91FWnlFZ9x70=";
  };

  # BuildBuddy's shared.bazelrc sets `common:linux --repo_env=PATH=/usr/bin:/bin`
  # for `local_git` (which runs `git`), and genrule `//tools/agents/claude:setup_ts`
  # invokes `perl` on PATH.
  g = (genovese.fromBazelVersion "9.4.0").configure {
    unhermeticNativeBuildInputs =
      pkgs: with pkgs; [
        git
        perl
      ];
  };

  target = "//app:app_bundle";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ];
in
g.lib.bazelBuild {
  name = "buildbuddy-app-bundle";
  inherit pkgs src target;
  nativeBuildInputs = commonNativeBuildInputs;
  bazelCommonArgs = [ "--bes_backend=" ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    bazelCommonArgs = [ "--bes_backend=" ];
    unpackSourceDir = true;

    materializers = [
      (g.contrib.materializers.rules_go { })
      (g.contrib.materializers.rules_js { })
    ];

    repoHashes = {
      "aspect_rules_esbuild++esbuild+npm__esbuild_0.19.9" =
        "sha256-lvSEjIhwX90LeHR5IXVvqOa2IHJqihsK95ModVe2cM8=";
      "aspect_rules_ts++ext+npm_typescript" = "sha256-y9/bAmDUAUH9E4DzGxPCyCUeR8t1VW78fGeNMnlZig4=";
      "aspect_rules_ts++ext+npm_typescript6" = "sha256-6EVq25Rd5LNDaSnFI1aCxY2f01CYGQ7uxqk7ueLzsOc=";
      "gazelle++go_deps+co_honnef_go_tools" = "sha256-UzmBqypMgv/CvJjgSdyc69O1PCVtaOFVgwQhRas20Zk=";
      "gazelle++go_deps+com_github_aymanbagabas_go_udiff" =
        "sha256-ftt2ceIh1o5XR54gWR/L/8O5hMYg6fOmWsUztJ1nLdU=";
      "gazelle++go_deps+com_github_bazel_contrib_buildtools_v10" =
        "sha256-YqjBTO4O0Pitg5Z2Op+4l+j8vPq9X1uRkmuqTOLRaYI=";
      "gazelle++go_deps+com_github_burntsushi_toml" =
        "sha256-gnJ1Hx4uyy3gEbRZQiUbOgValD0y1ChdvERxO41AHzA=";
      "gazelle++go_deps+com_github_nishanths_exhaustive" =
        "sha256-oQtxOoITqN8vrO4vrwKtHd1GNrubmgm0HpOaFbwNOYg=";
      "gazelle++go_deps+com_github_planetscale_vtprotobuf" =
        "sha256-KnY4PQ28tTJYWGMOWHlEI38mf7B960biw7sYcQfkXQI=";
      "gazelle++go_deps+io_kythe" = "sha256-50lJjVnXZFeBCkmJA8ylT7ggj0TFrVUa6r5XnrC4KMk=";
      "gazelle++go_deps+org_golang_google_protobuf" =
        "sha256-bjk4nY9QpLOqsQ90Q5QqlMDehGiRweQmviIEeOgrV+Q=";
      "gazelle++go_deps+org_golang_x_exp_typeparams" =
        "sha256-STTKLvm5uyHOeG4f0FXdVdOvT7xPK5Btg4e5bBnX22U=";
      "gazelle++go_deps+org_golang_x_mod" = "sha256-xJG/FYZ+D4EKG+BQGb9idMN2QenOATyDKq+4lEdi7mE=";
      "gazelle++go_deps+org_golang_x_sync" = "sha256-Oax+K1uXc3f50djcAwf/1Wa/4qbQ9fNwm0HK9kw1MwI=";
      "gazelle++go_deps+org_golang_x_tools" = "sha256-rpKgc6CWaVsH4QY0zG7YkgmWY68tFIxyDwGoIM9uYus=";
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
          "sha256-gMp60O16crnSb3+/GK15KPku9hyr0BT58Zm8eN00O8o=";
        "aspect_rules_swc++swc+swc_linux-x64-gnu" = "sha256-4uk/QaMknJ1VqtrRyBNsO+osP38tNJNuHg4OM4QCxag=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-WHJsoA6Ld+ccymp+xufJpNvJeeJB5JRSmlTZAIsoLL0=";
        "protobuf++protoc+prebuilt_protoc.linux_x86_64" =
          "sha256-SLk5i9w68BmAL8jRX7S+ny37LIayoUtcfiL9++CDF+Y=";
        "rules_nodejs++node+nodejs_linux_amd64" = "sha256-TjkbUi/vPefSOxg+/dmUOjHSM1LH1qPvim9kkwdxyXo=";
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
          "sha256-pm1PwvtJryRBDyuPXrgoMhv79dxjqKatQyvm9L0yCM8=";
        "aspect_rules_swc++swc+swc_linux-arm64-gnu" = "sha256-UWiyuLcWUlg3rT+nthuzMZt30z2HjkTx9us+ZjDEuDA=";
        "bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-ozoEb3YS8SzU+z+/O85GELf1p8xSpvwqPsZ1ttqD+bo=";
        "protobuf++protoc+prebuilt_protoc.linux_aarch_64" =
          "sha256-SlR3A5sENBHXPegVDVpdKgal1BhhBcOXkQ2tmrbFxNo=";
        "rules_nodejs++node+nodejs_linux_arm64" = "sha256-aMmx5Bk0ftDtl55n0KgqopULBEi0Icb7XIbhUhsP+Os=";
        "tar.bzl++toolchains+bsd_tar_toolchains_linux_arm64" =
          "sha256-mOJOBaxMZPsj331o5QTHoElinVgiaC0kZptpvJeV8UQ=";
        "yq.bzl++yq+yq_linux_arm64" = "sha256-eDnDZM7MhMNPjzbK4pePgHSYaSSAzEsJe+iuRvJx6s0=";
      };
    };
  };
}
