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

  versionsLib = import ./versions.nix { inherit lib; };
  versions = import ./versions.generated.nix;

  latestMajor = head versionsLib.supportedMajorVersions;
  latestVersion = versions.latest.${latestMajor};

  bootstrapBazelLib = import ./lib/default.nix {
    inherit
      lib
      versions
      fenix
      crane
      ;
  };
  bazelLib = bootstrapBazelLib.fromBazelVersion latestVersion;
in
{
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

  contrib = import ./contrib { inherit lib; };

  # --- Convenience exports of library re-instantiators ---

  inherit (bazelLib)
    fromBazelversionFile
    fromBazelVersion
    fromDownloadSet
    fromBazels
    ;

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
        bootstrapBazelLib.mkBazel {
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
}
