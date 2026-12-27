{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchFromGitHub {
    owner = "google";
    repo = "quiche";
    rev = "211fce416c9fd61ffe79113e79d0c835e5465409";
    hash = "sha256-TZQ9LLAvcBk0A0OJFl4+OXw14S1QUvRNKPuE12T54jo=";
  };

  # Re-instantiate genovese with the Bazel version pinned in upstream's .bazelversion (8.2.1).
  g = genovese.fromBazelversionFile "${src}/.bazelversion";

  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
g.lib.bazelBuild {
  name = "quiche-balsa";
  inherit pkgs src;
  target = "//quiche:balsa";
  bazelBuildArgs = [
    "--copt=-I${pkgs.icu.dev}/include"
    "--host_copt=-I${pkgs.icu.dev}/include"
    "--cxxopt=-isystem"
    "--cxxopt=${pkgs.icu.dev}/include"
  ]
  # Clang 22's headers on Nixpkgs Darwin fail rules_cc's layering_check and
  # need an explicit deployment target under Bazel's `env -`.
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [
    "--features=-layering_check"
    "--host_features=-layering_check"
    "--copt=-mmacosx-version-min=14.0"
    "--host_copt=-mmacosx-version-min=14.0"
  ];
  nativeBuildInputs = commonNativeBuildInputs;
  buildInputs = [
    pkgs.icu
  ]
  ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ "//quiche:balsa" ];
    nativeBuildInputs = commonNativeBuildInputs;
    repoHashes = {
      "aspect_bazel_lib++toolchains+bats_toolchains" =
        "sha256-HpRML7P34OoRCcyQDS47OsoAtKeBDlAvH9AVSlADdTg=";
      "+_repo_rules+com_google_googleurl" = "sha256-+tb9TOo63dQu1Fh1H/7y2oQhAcRB+oeAeL1Z+SkuMo4=";
    };
  };
}
