# Run `bazel test` as a derivation to run a set of tests.
#
# This derivation creates no output of its own, and will only build when all
# the given test targets build and run successfully.
{
  mkBazelDerivation,
  commonBazelStartupArgs,
  commonBazelCommonArgs,
  commonBazelTestArgs,
}:
{
  # The Nixpkgs package set to use.
  pkgs,
  # The test targets to run, as a list of strings.
  targets,
  # Extra startup arguments to pass to Bazel.  This should be a list of strings.
  # These will be passed to every Bazel invocation.
  bazelStartupArgs ? [ ],
  # Extra arguments to pass to Bazel.  This should be a list of strings.
  # These will be passed to every Bazel invocation.
  #
  # It is recommended to use this for arguments that are not specific to the
  # build command over `bazelBuildArgs`, because if those arguments change the
  # target platform, the install phase may fail to find the built files.
  bazelCommonArgs ? [ ],
  # Extra test arguments to pass to Bazel when building/testing the given
  # targets.  This should be a list of strings.  These will only be passed to
  # the Bazel test invocation.
  #
  # If you are using `bazelTest` directly, this can be used indistinguishably
  # with `bazelCommonArgs`, but it is recommended to separate the common args
  # if your setup also contains a `bazelBuild` derivation to minimize the number
  # of differences between your build and test setup.
  bazelTestArgs ? [ ],
  # The --compilation_mode flag to pass to Bazel when building the test targets.
  # If not given, defaults to "dbg".
  compilationMode ? "dbg",
  ...
}@args:
let
  inherit (pkgs) lib;

  rest = lib.removeAttrs args [
    "pkgs"
    "targets"
    "bazelStartupArgs"
    "bazelCommonArgs"
    "bazelTestArgs"
    "compilationMode"
  ];

  vendorDir = args.vendorDir or null;
  vendorCommonArgs = if vendorDir != null then vendorDir.bazelCommonArgs or [ ] else [ ];

  startupArgs = lib.escapeShellArgs (commonBazelStartupArgs ++ bazelStartupArgs);
  commonArgs = lib.escapeShellArgs (commonBazelCommonArgs ++ vendorCommonArgs ++ bazelCommonArgs);
  testArgs = lib.escapeShellArgs (commonBazelTestArgs ++ bazelTestArgs);

  testTargets = lib.escapeShellArgs targets;
in
if builtins.hasAttr "phases" rest then
  throw "Unsupported attribute in bazelTest: phases."
else
  mkBazelDerivation (
    rest
    // {
      inherit pkgs;
      doCheck = true;
      phases = [
        "unpackPhase"
        "checkPhase"
        "installPhase"
      ];

      checkPhase = ''
        runHook preCheck
        bazel ${startupArgs} test --compilation_mode=${compilationMode} ${commonArgs} ${testArgs} ${testTargets}
        runHook postCheck
      '';

      # TODO: Expose coverage, undeclared test outputs and test logs in the
      #       derivation output instead of exposing nothing.
      installPhase = ''
        runHook preInstall
        touch $out
        runHook postInstall
      '';
    }
  )
