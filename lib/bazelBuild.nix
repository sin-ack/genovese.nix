# A derivation that runs a Bazel build for the given target, and
# exposes the resulting output files as its outputs.
#
# Because Bazel builds are mostly-hermetic but may nevertheless depend on some
# host libraries, and to make the derivation's result work correctly within the
# context of Nixpkgs, you must pass the appropriate buildInputs to the
# derivation (though, hopefully, if your build is actually hermetic, you
# shouldn't have to pass any nativeBuildInputs at all).  buildBazel
# automatically adds autoPatchelfHook and will patch the binaries in the
# resulting output with your buildInputs so that they will work correctly.
#
# If the built target exposes an executable, you can set `meta.mainProgram` to
# create a wrapper under `$out/bin/` with that name.
{
  mkBazelDerivation,
  bazelTest,
  commonBazelStartupArgs,
  commonBazelCommonArgs,
  commonBazelBuildArgs,
}:
{
  # The Nixpkgs package set to use for the derivation.
  pkgs,
  # The target to build with Bazel.  This should be a label in the form of
  # "//path/to/package:target".  Note that only a single target can be built
  # at a time.
  target,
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
  # Extra build arguments to pass to Bazel when building the target.  This
  # should be a list of strings.  These will only be passed to the Bazel build
  # invocation.
  bazelBuildArgs ? [ ],
  # A set of test targets to run, associated with this derivation.  If none are
  # given, checkPhase is skipped and no tests will be run.
  tests ? [ ],
  # If `tests` is given, will be passed as extra arguments to pass to Bazel when
  # building/running the tests.  These will only be passed to the Bazel test
  # invocation.
  bazelTestArgs ? [ ],
  # The --compilation_mode flag to pass to Bazel when building the target.  If
  # not given, defaults to "opt".
  compilationMode ? "opt",
  # The --compilation_mode flag to pass to the bazelTest derivation that is
  # generated for the tests.  If not given, defaults to `compilationMode` to
  # avoid build duplication.  However, you may want to set this to "dbg"
  # explicitly to get more useful test backtraces, but this will result in
  # most targets being built twice (once for the main target and once for the
  # tests).
  testsCompilationMode ? compilationMode,
  ...
}@args:
let
  inherit (pkgs) lib;

  rest = lib.removeAttrs args [
    "pkgs"
    "target"
    "bazelStartupArgs"
    "bazelCommonArgs"
    "bazelBuildArgs"
    "tests"
    "bazelTestArgs"
    "compilationMode"
    "testsCompilationMode"
  ];

  vendorDir = args.vendorDir or null;
  vendorCommonArgs = if vendorDir != null then vendorDir.bazelCommonArgs or [ ] else [ ];

  startupArgs = lib.escapeShellArgs (commonBazelStartupArgs ++ bazelStartupArgs);
  commonArgs = lib.escapeShellArgs (
    commonBazelCommonArgs
    ++ vendorCommonArgs
    ++ bazelCommonArgs
    ++
      # --remote_download_toplevel is the default in Bazel 8+, but we add it again
      # here, because if the user sets --remote_download_minimal in their
      # .bazelrc, the runfiles tree won't be materialized and installPhase will
      # fail.
      [ "--remote_download_toplevel" ]
  );
  buildArgs = lib.escapeShellArgs (commonBazelBuildArgs ++ bazelBuildArgs);

  mainProgram = args.meta.mainProgram or null;
in
if rest ? phases then
  throw "Unsupported attribute in bazelBuild: phases."
else if lib.strings.hasInfix " " target then
  throw ''
    Target must be a single Bazel label, without spaces.  If you were trying to
    pass arguments to Bazel, use the `bazelStartupArgs`, `bazelCommonArgs` or
    `bazelBuildArgs` attributes instead.
  ''
else
  mkBazelDerivation (
    rest
    // {
      inherit pkgs;
      nativeBuildInputs =
        (rest.nativeBuildInputs or [ ])
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          pkgs.autoPatchelfHook
        ]
        ++ [
          pkgs.pkgsBuildBuild.jq
          pkgs.makeBinaryWrapper
        ]
        # If the user has provided tests, expose that as a bazelTest derivation
        # and depend on it so that we run it first, as part of the checkPhase.
        # (It doesn't matter which order we run it in, really, since the build
        # will be incremental anyhow.)
        ++ (lib.optionals (tests != [ ]) [
          (bazelTest (
            (builtins.intersectAttrs {
              version = null;
              src = null;
              vendorDir = null;
            } rest)
            // lib.optionalAttrs (rest ? name) { name = "${args.name}-tests"; }
            // lib.optionalAttrs (rest ? pname) { pname = "${args.pname}-tests"; }
            // {
              inherit pkgs;
              bazel = args.bazel or null;
              targets = tests;
              compilationMode = testsCompilationMode;
              inherit bazelStartupArgs bazelCommonArgs bazelTestArgs;
            }
          ))
        ]);

      phases = [
        "unpackPhase"
        "buildPhase"
        "installPhase"
        # For autoPatchelfHook
        "fixupPhase"
      ];

      buildPhase = ''
        runHook preBuild
        bazel ${startupArgs} build --compilation_mode=${compilationMode} ${commonArgs} ${buildArgs} "${target}"
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall

        # Thankfully, because phases are part of a single derivation build,
        # Bazel server will persist, so these should essentially be "free" to run.
        execroot="$(bazel ${startupArgs} info ${commonArgs} execution_root)"
        result="$(bazel ${startupArgs} cquery ${commonArgs} --compilation_mode=${compilationMode} "${target}" --output=starlark --starlark:file=${./outputs.bzl})"
        if [ -z "$result" ]; then
          echo "Failed to get outputs for target: ${target}"
          exit 1
        fi

        echo "$result" | jq -c '.files[]' | while read -r file; do
          root="$(echo "$file" | jq -r '.root')"
          path="$(echo "$file" | jq -r '.path')"
          relativePath="''${path#"$root/"}"
          mkdir -p "$out/dist/$(dirname "$relativePath")"
          cp -rL "$execroot/$path" "$out/dist/$relativePath"
        done

        ${lib.optionalString (mainProgram != null) ''
          if [[ "$(echo "$result" | jq '.executable == null')" != "true" ]]; then
            root="$(echo "$result" | jq -r '.executable.root')"
            path="$(echo "$result" | jq -r '.executable.path')"
            relativePath="''${path#"$root/"}"

            if [[ ! -e "$out/dist/$relativePath" ]]; then
              mkdir -p "$out/dist/$(dirname "$relativePath")"
              cp -rL "$execroot/$path" "$out/dist/$relativePath"
            fi

            # FIXME: Is there a better way (ideally through Starlark) to
            #        determine whether runfiles exist?
            if [[ -e "$execroot/$path.runfiles" ]]; then
              cp -rL "$execroot/$path.runfiles" "$out/dist/$relativePath.runfiles"
              # MANIFEST contains absolute paths to the build sandbox which then
              # upsets Nix's audit-tmpdir check.
              rm -f "$out/dist/$relativePath.runfiles/MANIFEST"
            fi

            mkdir -p "$out/bin"
            makeWrapper "$out/dist/$relativePath" "$out/bin/${mainProgram}" \
              --inherit-argv0 \
              --set-default RUNFILES_DIR "$out/dist/$relativePath.runfiles"
          else
            echo "Target ${target} does is not executable, but meta.mainProgram was specified." >&2
            echo "Specify an executable target when using mainProgram." >&2
            exit 1
          fi
        ''}

        runHook postInstall
      '';
    }
  )
