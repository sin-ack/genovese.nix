{
  pkgs,
  genovese,
}:
let
  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "bazelbuild";
    repo = "bazel-skylib";
    rev = "f624b844552cd70daa9737ce7e2c07bd0f6c0ccf";
    hash = "sha256-6RyZnlQLu6z7sy/fGPsbfhRBASiV2GuB17FzuXBUg+I=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "bazel-skylib-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';

  targets = [
    "//tests:dicts_tests"
    "//tests:paths_tests"
    "//tests:types_tests"
    "//tests:versions_tests"
  ];
in
genovese.lib.bazelTest {
  name = "bazel-skylib-tests";
  inherit pkgs src targets;
  vendorDir = genovese.lib.bazelVendor {
    inherit pkgs src targets;
  };
}
