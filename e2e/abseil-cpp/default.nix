{
  pkgs,
  genovese,
}:
let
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
in
genovese.bazelTest {
  name = "abseil-cpp-tests";
  inherit pkgs src targets;
  nativeBuildInputs = [ pkgs.stdenv.cc ];
  vendorDir = genovese.bazelVendor {
    inherit pkgs src targets;
    nativeBuildInputs = [ pkgs.stdenv.cc ];
  };
}
