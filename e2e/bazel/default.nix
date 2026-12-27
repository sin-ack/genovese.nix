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
    repoHashes = {
      "llvm++llvm+llvm-project" = "sha256-gOBByfdZ6QE4//mn362zP3uP7qSOq4psP4DHHPICrgA=";
      "rules_rs++crate+protobuf_crates__linkme-0.3.36" =
        "sha256-UWoaqbyhi6L9e8BLjvAVCDK5IKcBDUZS6jiiUkWl1I4=";
      "rules_rs++crate+protobuf_crates__linkme-impl-0.3.36" =
        "sha256-M2SmGT/Svw+cnpm32V5eeBc0uTcEwOzLXHn2lGdxZ2U=";
      "rules_rs++crate+protobuf_crates__paste-1.0.15" =
        "sha256-sypTpmZ2lsuVt3JzbaOnlcOBmFOj0i0Q6fmM7ctSakk=";
      "rules_rs++crate+protobuf_crates__proc-macro2-1.0.107" =
        "sha256-CFp5j70SSf5V+wzQPSR4HykDdeJgVkJEtJkKzVfNMSQ=";
      "rules_rs++crate+protobuf_crates__quote-1.0.47" =
        "sha256-8jmq+pUzwvEt7Q1YV0+uhtQhz1peTBROZNNfHeNrXE8=";
      "rules_rs++crate+protobuf_crates__syn-2.0.119" =
        "sha256-PmadLCXZ+0JQKS98FShSTfpdjQmvakn4QB8/OoxqhEI=";
      "rules_rs++crate+protobuf_crates__unicode-ident-1.0.27" =
        "sha256-UHyYHdeUwV1izR4/MAsk0V0UQF7pw9FJnD84ykAqrv4=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "bazel_lib++toolchains+copy_to_directory_linux_amd64" =
          "sha256-PhnxN9NORgDtlZtsOZNp5ASzWfUCz+fnFPhp5Os6xb0=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-WHJsoA6Ld+ccymp+xufJpNvJeeJB5JRSmlTZAIsoLL0=";
        "rules_python++python+python_3_11_x86_64-unknown-linux-gnu" =
          "sha256-YrJfb5V9YH7bJpf3qmuUeGaxYa+zwBBfBCv2AGXk6TI=";
        "rules_rs++toolchains+cargo_linux_x86_64_1_100_0" =
          "sha256-GXQK8LCRBnZ3g0XpFhChL0B85goK4xMmAb1LNC6D+T8=";
        "rules_rs++toolchains+clippy_linux_x86_64_1_100_0" =
          "sha256-zExrYqgUC/w5R7YHlqtUZBrJ/QpV+EyJd66M5qK0HX8=";
        "rules_rs++toolchains+rust_stdlib_x86_64_unknown_linux_gnu_1_100_0" =
          "sha256-lYsfxDUiQ0oGFUPn33Fxx4Fe0kN1s67lZXCOXL+gvy8=";
        "rules_rs++toolchains+rustc_linux_x86_64_1_100_0" =
          "sha256-o6vV11sH+zhrlyj0fj+lHiVXkQWbUt6FInh13YSU2kw=";
      };
    };
  };
}
