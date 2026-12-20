let
  mkLib =
    {
      # Nixpkgs library.
      lib,
      # The versions.generated.nix file.
      versions,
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
    }@args:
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

      # Helper to generate the mkBazels from a known version.
      mkMkBazelsKnown =
        version:
        if !(versions.versions ? ${version}) then
          throw ''
            Bazel version ${version} is currently not supported.  Please use
            either:

            - `fromDownloadSet` with a download set (see `fromDownloadSet`'s
              documentation for the expected form), or
            - `fromBazels` with your custom Bazel derivation.

            If the given Bazel version was recently released, please make sure you
            are using the latest version of genovese.nix, or give it a few hours
            for the Bazel version list to be re-generated.  If you're still seeing
            this message after a few hours, please file a bug report.
          ''
        else
          mkMkBazels version versions.versions.${version};

      # Helper to generate the mkBazels with the given download set.
      mkMkBazels =
        version:
        lib.mapAttrs (
          buildSystem: attrs:
          (
            pkgs:
            mkBazel {
              inherit version;
              inherit pkgs;
              inherit (attrs) url hash;
            }
          )
        );

      self =
        let
          # Re-instantiate this library with the given .bazelversion file, which
          # must contain a single line with a Bazel version number.
          fromBazelversionFile =
            bazelversion:
            let
              versionLine = lib.trim (builtins.head (lib.splitString "\n" (builtins.readFile bazelversion)));
              versionMatch = lib.mapNullable (builtins.match "([0-9]+\\.[0-9]+\\.[0-9]+)") versionLine;
              version = lib.mapNullable builtins.head versionMatch;
            in
            if version == null then
              throw "Could not extract Bazel version from ${bazelversion}.  Please file a bug report."
            else
              fromBazelVersion version;

          # Re-instantiate this library with the given Bazel version.
          # The version must be one supported by this library.
          fromBazelVersion =
            version:
            mkLib (
              args
              // {
                mkBazels = mkMkBazelsKnown version;
              }
            );

          # Re-instantiate this library with a version and an attrset of the
          # following form (referred hereafter as a "download set"):
          #
          # {
          #   <system> = {
          #     url = <url>;
          #     hash = <hash>;
          #   };
          # }
          #
          # This allows using an official Bazel release that is not (yet) supported
          # by this library, or a custom Bazel build.
          fromDownloadSet =
            version: downloadSet:
            mkLib (
              args
              // {
                mkBazels = mkMkBazels version downloadSet;
              }
            );

          # Re-instantiate this library with an attrset of the following form:
          #
          # {
          #   <system> = <Bazel derivation for <system>>;
          # }
          #
          # This allows substituting the Bazel derivations used by the library with
          # your own.
          fromBazels =
            bazels:
            mkLib (
              args
              // {
                mkBazels = lib.mapAttrs (buildSystem: drv: (pkgs: drv)) bazels;
              }
            );
          # TODO: Expose a fromMkBazels?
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

          # Re-instantiators

          inherit
            fromBazelversionFile
            fromBazelVersion
            fromDownloadSet
            fromBazels
            ;

          # Instantiate Bazel for the build platform of the given Nixpkgs package
          # set.  This allows you to obtain the Bazel executable this library is
          # instantiated with and use it in places like e.g. shells.
          bazelFor = pkgs: mkBazels.${pkgs.stdenv.buildPlatform.system} pkgs;
        };
    in
    self;
in
mkLib
