# This file is responsible for managing, and automatically generating,
# the versions.generated.nix file.
let
  # NOTE: Bump this when upstream drops LTS support for a major version of Bazel.
  # NOTE: Keep this in reverse order!
  defaultSupportedMajorVersions = [
    "9"
    "8"
  ];
in
{
  lib,
  # Major versions of Bazel that are supported by this flake.
  supportedMajorVersions ? defaultSupportedMajorVersions,
}:
{
  inherit supportedMajorVersions;

  # TODO: Add a script that automatically generates versions.generated.nix from
  #       Bazel's GitHub releases.
}
