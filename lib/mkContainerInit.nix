# This derivation provides a small static binary that is used to initialize
# the sandbox under NixOS.
{ }:
{ pkgs }:
pkgs.runCommandCC "bazel-container-init"
  {
    buildInputs = [ pkgs.stdenv.cc.libc.static ];
  }
  # bash
  ''
    $CC -static -Os -s -o $out ${./container-init.c}
  ''
