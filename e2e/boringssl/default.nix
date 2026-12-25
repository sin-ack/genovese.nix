{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchFromGitHub {
    owner = "google";
    repo = "boringssl";
    rev = "9ad24e37bd811266de61a78e96e79b115c74ce1a";
    hash = "sha256-uh3I6KLv+SwEBN2PMZuuvhVRCwY/PsQGcQfsiXVRi10=";
  };

  # Re-instantiate genovese with the Bazel version pinned in upstream's .bazelversion (8.6.0).
  g = genovese.fromBazelversionFile "${src}/.bazelversion";
in
g.bazelBuild {
  name = "bssl";
  inherit pkgs src;
  target = "//:bssl";
  meta.mainProgram = "bssl";
  nativeBuildInputs = [ pkgs.stdenv.cc ];
  buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  vendorDir = g.bazelVendor {
    inherit pkgs src;
    targets = [ "//:bssl" ];
    nativeBuildInputs = [ pkgs.stdenv.cc ];
  };
}
