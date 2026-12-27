{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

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
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
genovese.lib.bazelTest {
  name = "re2-tests";
  inherit pkgs src targets;
  # Clang header module checking rejects re2's transitive absl includes on
  # Darwin.
  bazelTestArgs = lib.optionals pkgs.stdenv.buildPlatform.isDarwin [
    "--features=-layering_check"
    "--host_features=-layering_check"
  ];
  nativeBuildInputs = commonNativeBuildInputs;
  vendorDir = genovese.lib.bazelVendor {
    inherit pkgs src targets;
    nativeBuildInputs = commonNativeBuildInputs;
  };
}
