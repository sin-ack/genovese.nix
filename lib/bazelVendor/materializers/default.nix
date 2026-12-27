{
  pkgs,
  nativeBuildInputs,
  fileSource,
  gitOverrideHashes,
}:
{
  httpArchive = import ./httpArchive.nix { inherit (pkgs) lib; };
  httpFile = import ./httpFile.nix { inherit (pkgs) lib; };
  httpJar = import ./httpJar.nix { inherit (pkgs) lib; };
  # FIXME: Normalize the imports of this somehow
  gitRepository = import ./gitRepository.nix {
    inherit
      pkgs
      nativeBuildInputs
      fileSource
      gitOverrideHashes
      ;
  };
}
