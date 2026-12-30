# Main library entrypoint for genovese.nix.
#
# You can import the library in the following ways:
#
# - With flakes:
#
#   ```nix
#   outputs = {self, ...}@inputs:
#     let
#       genovese = import inputs.genovese {};
#     in
#     # ...
#   ```
#
# - With native Nix modules (e.g. fetching inputs via Tack):
#
#   ```nix
#   let
#     inputs = import ./.tack;
#     genovese = import inputs.genovese {};
#   in
#   # ...
#   ```
{
  # The Nixpkgs library to use.
  lib ? (import ./.tack).nixpkgs.lib,
  # The Fenix package to use.  You can replace this to replace the version of
  # Rust used for Genovese's internal tools.
  fenix ? (import ./.tack).fenix,
  # The Crane package to use.
  crane ? (import ./.tack).crane,
}:
let
  inherit (builtins) head;
  versions = import ./versions.generated.nix;

  # --- Helpers ---

  # Helper to generate the mkBazels from a known version.
  mkMkMkBazelsKnown =
    version: mkBazel:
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
      mkMkMkBazels version mkBazel versions.versions.${version};

  # Helper to generate the mkBazels with the given download set.
  mkMkMkBazels =
    version: mkBazel:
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

  mkLib =
    {
      lib,
      fenix,
      crane,
      mkMkBazels ? null,
      # Configuration
      bazelStartupArgs ? null,
      bazelCommonArgs ? null,
      bazelBuildArgs ? null,
      bazelTestArgs ? null,
      enableInstallBaseShim ? null,
      enableAppCds ? null,
      unhermeticNativeBuildInputs ? null,
      unsafeDisableDarwinUnhermeticEnvPath ? null,
    }@args:
    let
      effectiveConfiguration = lib.filterAttrs (_: v: v != null) {
        inherit
          bazelStartupArgs
          bazelCommonArgs
          bazelBuildArgs
          bazelTestArgs
          enableInstallBaseShim
          enableAppCds
          unhermeticNativeBuildInputs
          unsafeDisableDarwinUnhermeticEnvPath
          ;
      };

      # --- Initialization ---

      versionsLib = import ./versions.nix { inherit lib; };
      latestMajor = head versionsLib.supportedMajorVersions;
      latestVersion = versions.latest.${latestMajor};

      effectiveMkMkBazels = if mkMkBazels != null then mkMkBazels else mkMkMkBazelsKnown latestVersion;
      bazelLib = import ./lib (
        {
          inherit lib fenix crane;
          mkMkBazels = effectiveMkMkBazels;
        }
        // effectiveConfiguration
      );

      # --- Bazel re-instantiators ---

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
            mkMkBazels = mkMkMkBazelsKnown version;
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
            mkMkBazels = mkBazel: mkMkMkBazels version mkBazel downloadSet;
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
            mkMkBazels = _: lib.mapAttrs (buildSystem: drv: (pkgs: drv)) bazels;
          }
        );
      # TODO: Expose a fromMkBazels?

      # --- Configuration re-instantiators ---

      # Re-configure genovese.nix with the given arguments.  To see which options
      # are available, please see the documentation in lib/default.nix.
      #
      # To reset a particular configuration to its default value, pass `null`.
      configure =
        configArgs:
        let
          newConfig = lib.intersectAttrs {
            bazelStartupArgs = null;
            bazelCommonArgs = null;
            bazelBuildArgs = null;
            bazelTestArgs = null;
            enableInstallBaseShim = null;
            enableAppCds = null;
            unhermeticNativeBuildInputs = null;
            unsafeDisableDarwinUnhermeticEnvPath = null;
          } configArgs;

          newEffectiveConfig = lib.filterAttrs (_: v: v != null) (effectiveConfiguration // newConfig);
        in
        if newConfig != configArgs then
          throw "Unknown args supplied to genovese.configure: ${lib.concatStringsSep ", " (lib.subtractLists (lib.attrNames newConfig) (lib.attrNames configArgs))}"
        else if effectiveConfiguration == newEffectiveConfig then
          # Nothing to do, since configuration hasn't changed.
          self
        else
          mkLib (args // newConfig);

      self = {
        # The versions of Bazel supported by this library.
        inherit versions;

        # The library itself.  By default, the library is instantiated with the
        # latest supported version of Bazel.
        #
        # Common functions you'll want to use:
        # - `lib.fromBazelversionFile`: Re-instantiate the library with your
        #   project's `.bazelversion` file.
        # - `lib.bazelBuild`: Build a Bazel target and return it as a Nix
        #   derivation.
        # - `lib.bazelTest`: Run a Bazel test target and return its outputs as a Nix
        #   derivation.  (Also see `lib.bazelBuild`'s `tests` argument.)
        # - `lib.bazelRun`: A Bazel-native alternative to `pkgs.runCommand` for
        #   those who prefer to keep their build logic in Bazel rather than Nix
        #   (like me :).
        lib = bazelLib;

        # "Contrib" modules which are intended for vertical integration with
        # different projects and libraries.
        contrib = import ./contrib { inherit lib; };

        # --- All re-instantiators ---

        inherit
          fromBazelversionFile
          fromBazelVersion
          fromDownloadSet
          fromBazels
          configure
          ;

        # --- Helpers ---

        # Return an attrset of all Bazel versions this package currently supports
        # with aliases, built for the build platform of the given Nixpkgs package set.
        #
        # This is useful if you just want a pre-configured Bazel binary instead of
        # using the utility functions in `lib`.
        #
        # Example layout, assuming latest version is Bazel 9.4.0:
        #
        #     default = bazel_9;
        #
        #     bazel_9 = bazel_9_4_0;
        #     bazel_9_4_0 = <derivation for Bazel 9.4.0>;
        #     bazel_9_3_4 = ...;
        #     # ...
        #
        #     bazel_8 = bazel_8_8_2;
        #     bazel_8_8_2 = <derivation for Bazel 8.8.2>;
        #     # ...
        mkPackages =
          pkgs:
          let
            buildSystem = pkgs.stdenv.buildPlatform.system;

            derivations = builtins.mapAttrs (
              version: buildSystems:
              bazelLib.mkBazel {
                inherit version;
                inherit pkgs;
                inherit (buildSystems.${buildSystem}) url hash;
              }
            ) versions.versions;

            majorVersions = lib.genAttrs versionsLib.supportedMajorVersions (
              majorVersion: derivations.${versions.latest.${majorVersion}}
            );

            normalizeVersion = version: "bazel_" + (lib.replaceString "." "_" version);

            normalizedMajorVersions = lib.mapAttrs' (
              majorVersion: drv: lib.nameValuePair (normalizeVersion majorVersion) drv
            ) majorVersions;
            normalizedVersions = lib.mapAttrs' (
              version: drv: lib.nameValuePair (normalizeVersion version) drv
            ) derivations;
          in
          {
            default = majorVersions.${latestMajor};
          }
          // normalizedMajorVersions
          // normalizedVersions;
      };
    in
    self;
in
mkLib { inherit lib fenix crane; }
