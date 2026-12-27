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

  commonNativeBuildInputs = [
    pkgs.stdenv.cc
    pkgs.python3
  ]
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
genovese.lib.bazelBuild {
  name = "protoc";
  inherit pkgs src;
  target = "//:protoc";
  meta.mainProgram = "protoc";
  bazelBuildArgs = [
    "--copt=-Wno-error"
    "--host_copt=-Wno-error"
  ]
  # Protobuf uses C++17 aligned allocation, which requires macOS >= 10.13
  # (apple_support defaults to 10.11).
  ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [
    "--macos_minimum_os=14.0"
    "--host_macos_minimum_os=14.0"
  ];
  nativeBuildInputs = commonNativeBuildInputs;
  buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  vendorDir = genovese.lib.bazelVendor {
    inherit pkgs src;
    targets = [ "//:protoc" ];
    nativeBuildInputs = commonNativeBuildInputs;
  };
}
