# Run a Bazel target as a derivation, with the given arguments.
#
# This derivation builder allows for a more Bazel-native alternative to
# `pkgs.runCommand` if you like to keep your build logic inside Bazel.
{ bazelBuild }:
{
  # The Nixpkgs package set to use.
  pkgs,
  # The name of the outer run derivation.
  name,
  # The target to run.  This should be a label in the form of
  # "//path/to/package:target".  This must be a single target.
  target,
  # Arguments to pass to the target at runtime.  Defaults to no arguments.
  args ? [ ],
  ...
}@theArgs:
let
  inherit (pkgs) lib;

  rest = lib.removeAttrs theArgs [
    "pkgs"
    "name"
    "target"
    "args"
  ];

  result = bazelBuild (
    rest
    // lib.optionalAttrs (rest ? pname) { pname = rest.pname + "-build"; }
    // {
      inherit pkgs;
      name = name + "-build";
      inherit target;
      meta = {
        mainProgram = name;
      };
    }
  );

  argsString = lib.escapeShellArgs args;
in
pkgs.runCommand name { } ''
  ${lib.getExe result} ${argsString}
''
