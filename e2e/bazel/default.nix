{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchFromGitHub {
    owner = "bazelbuild";
    repo = "bazel";
    rev = "fdd85c86597d252bae5d231324971832508ed6db";
    hash = "sha256-g8rq23px2zsV3bUNV4FB94kEEtIcfpo3U+h7SlLOfuI=";
  };

  # Re-instantiate genovese with the Bazel version pinned in upstream's .bazelversion (9.4.0).
  g = genovese.fromBazelversionFile "${src}/.bazelversion";

  commonNativeBuildInputs = [
    pkgs.stdenv.cc
    pkgs.python3
    pkgs.zip
    pkgs.unzip
    pkgs.which
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
g.lib.bazelBuild {
  name = "bazel";
  inherit pkgs src;
  target = "//src:bazel";
  meta.mainProgram = "bazel";
  # //src:embedded_jdk_minimal runs minimize_jdk.sh which expects `tar` on PATH.
  bazelCommonArgs = [
    "--action_env=PATH"
    "--host_action_env=PATH"
  ];
  nativeBuildInputs = commonNativeBuildInputs;
  buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ "//src:bazel" ];
    nativeBuildInputs = commonNativeBuildInputs;

    # rules_python's pycache symlinks embed the workspace root, which changes
    # when vendoring directly from a Nix store path.
    bazelCommonArgs = [ "--repo_env=RULES_PYTHON_PYCACHE_DIR=/dev/null" ];

    materializers = [ (g.contrib.materializers.rules_rs { }) ];

    repoHashes = {
      "llvm++llvm+llvm-project" = "sha256-gOBByfdZ6QE4//mn362zP3uP7qSOq4psP4DHHPICrgA=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "bazel_lib++toolchains+copy_to_directory_linux_amd64" =
          "sha256-PhnxN9NORgDtlZtsOZNp5ASzWfUCz+fnFPhp5Os6xb0=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-WHJsoA6Ld+ccymp+xufJpNvJeeJB5JRSmlTZAIsoLL0=";
        "rules_python++python+python_3_11_x86_64-unknown-linux-gnu" =
          "sha256-++5OSFrcY9NXFkMssL5aLLsI0KnA18FAt+kC/2+/X+M=";
        "rules_rs++toolchains+rustc_linux_x86_64_1_100_0" =
          "sha256-o6vV11sH+zhrlyj0fj+lHiVXkQWbUt6FInh13YSU2kw=";
      };
      aarch64-linux = {
        "bazel_lib++toolchains+copy_to_directory_linux_arm64" =
          "sha256-c3K7Hht7RyWaXhCIx7HLy1Ds+XfTYdabcZ2ACm9sJOU=";
        "bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-ozoEb3YS8SzU+z+/O85GELf1p8xSpvwqPsZ1ttqD+bo=";
        "rules_python++python+python_3_11_aarch64-unknown-linux-gnu" =
          "sha256-2ojhrvIGDnHDKCXQrtitclor+zbbLioVH77sOo1bVRg=";
        "rules_rs++toolchains+rustc_linux_aarch64_1_100_0" =
          "sha256-AoqRsnEJLFZJ2HXhM2E666NClVyX9Rz0knP7tb5oUtg=";
      };
    };
  };
}
