{
  # Nixpkgs library.
  lib,
  # The Fenix library, used as the toolchain for Genovese's Rust-based
  # tooling.
  fenix,
  # The Crane library, used for building the Rust tools.
  crane,
  # A mapping from build system names to functions that, when called with
  # a Nixpkgs package set, return a derivation that evaluates to a Bazel
  # binary for the Bazel version this library is instantiated with.
  #
  # The signature is:
  # { system = pkgs: derivation; ... }
  #
  # The default value of null is an internal-only value used for bootstrapping
  # and must not be relied upon by library consumers.
  mkBazels ? null,
  # --- Configuration ---
  # NOTE: If any configuration options are added here, please add them to
  #       default.nix in mkLib, effectiveConfiguration and configure as well.
  annoyingSeparatorToPreventConfigurationHeaderFromAttachingItselfToDocs ? null,
  # Extra startup arguments to pass to Bazel.  This should be a list of strings.
  # These will be passed to every Bazel invocation.
  bazelStartupArgs ? [ ],
  # Extra arguments to pass to Bazel.  This should be a list of strings.
  # These will be passed to every Bazel invocation, after the main command.
  #
  # It is recommended to use this for arguments that are not specific to the
  # build command over `bazelBuildArgs`, because if those arguments change the
  # target platform, the install phase may fail to find the built files.
  bazelCommonArgs ? [ ],
  # Extra build arguments to pass to Bazel when building the target.  This
  # should be a list of strings.  These will only be passed to the Bazel build
  # invocations.
  bazelBuildArgs ? [ ],
  # Extra test arguments to pass to Bazel when building/testing the given
  # targets.  This should be a list of strings.  These will only be passed to
  # the Bazel test invocations.
  bazelTestArgs ? [ ],
  # Whether to enable the install base shim for Bazel to reduce I/O during
  # Bazel invocations.  Disable this if you are having failures related to
  # the shim.
  enableInstallBaseShim ? true,
  # Whether to enable JVM AppCDS / AOT caching for Bazel's server JVM to
  # speed up cold Bazel startups inside derivations.
  enableAppCds ? true,
}:
let
  mkTools =
    { pkgs }:
    let
      rustToolchain =
        with fenix.packages.${pkgs.stdenv.buildPlatform.system};
        combine [
          latest.cargo
          latest.rustc
        ];

      craneLib = (crane.mkLib pkgs).overrideToolchain rustToolchain;
      cargoSource = craneLib.cleanCargoSource ../.;

      commonArgs = {
        src = cargoSource;
        strictDeps = true;
      };

      cargoArtifacts = craneLib.buildDepsOnly commonArgs;
    in
    {
      # TODO: clippy, doc, fmt, toml-fmt, audit, deny, nextest checks
      #       (once we figure out a way to propagate checks to flake)

      bzlmodDeps = craneLib.buildPackage (
        commonArgs
        // {
          inherit cargoArtifacts;
          inherit (craneLib.crateNameFromCargoToml { src = cargoSource; }) version;
          # TODO: Set to false once we use nextest.
          doCheck = true;

          pname = "bzlmod-deps";
          cargoExtraArgs = "-p bzlmod-deps";
          src = lib.fileset.toSource {
            root = ../.;
            fileset = lib.fileset.unions [
              ../Cargo.toml
              ../Cargo.lock
              (craneLib.fileset.commonCargoSources ../tools/bzlmod-deps)
            ];
          };

          meta = {
            mainProgram = "bzlmod-deps";
          };
        }
      );
    };

  mkContainerInit = import ./mkContainerInit.nix { };
  mkBazelRuntimeLibraries = import ./mkBazelRuntimeLibraries.nix { };
  mkBazelEnv = import ./mkBazelEnv.nix { inherit mkContainerInit mkBazelRuntimeLibraries; };
  mkBazel = import ./mkBazel.nix { inherit mkBazelEnv mkBazelRuntimeLibraries; };

  mkBazelDerivation = import ./mkBazelDerivation.nix {
    inherit mkBazels enableInstallBaseShim enableAppCds;
  };
  bazelTest = import ./bazelTest.nix {
    inherit mkBazelDerivation;
    commonBazelStartupArgs = bazelStartupArgs;
    commonBazelCommonArgs = bazelCommonArgs;
    commonBazelTestArgs = bazelTestArgs;
  };
  bazelBuild = import ./bazelBuild.nix {
    inherit mkBazelDerivation bazelTest;
    commonBazelStartupArgs = bazelStartupArgs;
    commonBazelCommonArgs = bazelCommonArgs;
    commonBazelBuildArgs = bazelBuildArgs;
  };
  bazelRun = import ./bazelRun.nix { inherit bazelBuild; };

  bazelVendor = import ./bazelVendor {
    inherit lib mkBazelDerivation mkTools;
    commonBazelStartupArgs = bazelStartupArgs;
    commonBazelCommonArgs = bazelCommonArgs;
    commonBazelBuildArgs = bazelBuildArgs;
  };
in
{
  inherit
    mkBazel
    mkBazelEnv
    mkBazelRuntimeLibraries
    mkContainerInit
    mkBazelDerivation
    bazelBuild
    bazelTest
    bazelRun
    bazelVendor
    ;

  # Instantiate Bazel for the build platform of the given Nixpkgs package
  # set.  This allows you to obtain the Bazel executable this library is
  # instantiated with and use it in places like e.g. shells.
  bazelFor = pkgs: mkBazels.${pkgs.stdenv.buildPlatform.system} pkgs;
}
