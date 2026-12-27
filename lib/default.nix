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

  mkBazelDerivation = import ./mkBazelDerivation.nix { inherit mkBazels; };
  bazelTest = import ./bazelTest.nix { inherit mkBazelDerivation; };
  bazelBuild = import ./bazelBuild.nix { inherit mkBazelDerivation bazelTest; };
  bazelRun = import ./bazelRun.nix { inherit bazelBuild; };

  bazelVendor = import ./bazelVendor.nix { inherit mkBazelDerivation mkTools; };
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
