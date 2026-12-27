{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "abseil";
    repo = "abseil-cpp";
    rev = "690f0f475e714f63cdf88a800e8c715a8080f30d";
    hash = "sha256-Qnkq0fIgrv+noJXFMqCzziDYsPvk/VL2iMa+OySDx+4=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "abseil-cpp-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';

  targets = [
    "//absl/strings:ascii_test"
    "//absl/strings:str_format_test"
  ];
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
genovese.lib.bazelTest {
  name = "abseil-cpp-tests";
  inherit pkgs src targets;
  # Clang 22's resource-dir headers (arm_acle.h, arm_neon.h) on Nixpkgs Darwin
  # are not covered by rules_cc's generated modulemap under layering_check, and
  # Bazel's `env -` strips MACOSX_DEPLOYMENT_TARGET from Nixpkgs's Clang wrapper.
  bazelTestArgs = lib.optionals pkgs.stdenv.buildPlatform.isDarwin [
    "--features=-layering_check"
    "--host_features=-layering_check"
    "--copt=-mmacosx-version-min=14.0"
    "--host_copt=-mmacosx-version-min=14.0"
  ];
  nativeBuildInputs = commonNativeBuildInputs;
  vendorDir = genovese.lib.bazelVendor {
    inherit pkgs src targets;
    nativeBuildInputs = commonNativeBuildInputs;
  };
}
