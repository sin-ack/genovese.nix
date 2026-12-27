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

  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
g.lib.bazelBuild {
  name = "bssl";
  inherit pkgs src;
  target = "//:bssl";
  meta.mainProgram = "bssl";
  # Nixpkgs Darwin's Clang 22 needs an explicit deployment target (Bazel's
  # `env -` strips MACOSX_DEPLOYMENT_TARGET) and `-layering_check` for split
  # store-path headers.
  bazelBuildArgs = lib.optionals pkgs.stdenv.buildPlatform.isDarwin [
    "--features=-layering_check"
    "--host_features=-layering_check"
    "--copt=-mmacosx-version-min=14.0"
    "--host_copt=-mmacosx-version-min=14.0"
    "--copt=-Wno-error=#warnings"
    "--host_copt=-Wno-error=#warnings"
  ];
  nativeBuildInputs = commonNativeBuildInputs;
  buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ "//:bssl" ];
    nativeBuildInputs = commonNativeBuildInputs;
  };
}
