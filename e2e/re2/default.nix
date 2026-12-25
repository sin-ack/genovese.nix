{
  pkgs,
  genovese,
}:
let
  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "google";
    repo = "re2";
    rev = "f8d59480c652c6ced3de7de5a54f43769c6feb1a";
    hash = "sha256-6M8XWzP0lNHtkUFVPO6pr+8gtBBhCRkjSlfx7vjfha0=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "re2-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';

  targets = [
    "//:dfa_test"
    "//:parse_test"
    "//:re2_test"
  ];
in
genovese.bazelTest {
  name = "re2-tests";
  inherit pkgs src targets;
  nativeBuildInputs = [ pkgs.stdenv.cc ];
  vendorDir = genovese.bazelVendor {
    inherit pkgs src targets;
    nativeBuildInputs = [ pkgs.stdenv.cc ];
  };
}
