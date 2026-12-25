{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "protocolbuffers";
    repo = "protobuf";
    rev = "b79e03025205c47871f021088bc632c70af9512c";
    hash = "sha256-RFFjZHtFwYmwfFiscMCBKN1oAMpFnKT6EqEeCFJWpSU=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "protobuf-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';
in
genovese.bazelBuild {
  name = "protoc";
  inherit pkgs src;
  target = "//:protoc";
  meta.mainProgram = "protoc";
  bazelBuildArgs = [
    "--copt=-Wno-error"
    "--host_copt=-Wno-error"
  ];
  nativeBuildInputs = [
    pkgs.stdenv.cc
    pkgs.python3
  ];
  buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  vendorDir = genovese.bazelVendor {
    inherit pkgs src;
    targets = [ "//:protoc" ];
    nativeBuildInputs = [
      pkgs.stdenv.cc
      pkgs.python3
    ];
  };
}
