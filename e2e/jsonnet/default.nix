{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchFromGitHub {
    owner = "google";
    repo = "jsonnet";
    rev = "2ef32abf3d5b83c24863949e8413b810d54c7f2a";
    hash = "sha256-yFxRp/YHaj1BtAAK5n5QcTBTl/a7m5pU5Wh65+sknT4=";
  };

  # Re-instantiate genovese with the Bazel version pinned in upstream's .bazelversion (8.5.1).
  g = genovese.fromBazelversionFile "${src}/.bazelversion";

  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
g.lib.bazelBuild {
  name = "jsonnet";
  inherit pkgs src;
  target = "//cmd:jsonnet";
  meta.mainProgram = "jsonnet";
  nativeBuildInputs = commonNativeBuildInputs;
  buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ "//cmd:jsonnet" ];
    nativeBuildInputs = commonNativeBuildInputs;
  };
}
