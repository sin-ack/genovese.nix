# Given a list of canonical repo names to materialize, on top of the given
# base repository cache and vendor repos, first materialize any Nix-based
# repos, then dispatch `materializeVendorDir` for all remaining specs
# needing Bazel vendor, in parallel.
{
  lib,
  mkRepositoryCache,
  mkVendorDir,
  materializeVendorDir,
}:
{
  startupArgs,
  commonArgs,
  pkgs,
  src,
  bazel,
  nativeBuildInputs,
  repoHashes,
  canonicalNames,
  baseRepositoryCacheFiles,
  baseVendorRepos,
  discoveredRepoSpecs,
}:
let
  repoFetchSpecs = lib.map (canonicalName: {
    name = canonicalName;
    spec =
      discoveredRepoSpecs.${canonicalName} or {
        needsBazelVendor = true;
        repositoryContents = null;
        repositoryCacheFiles = [ ];
      };
  }) canonicalNames;

  materializeParams =
    lib.foldl'
      (
        acc:
        {
          name,
          spec,
        }:
        {
          repositoryCacheFiles = acc.repositoryCacheFiles ++ spec.repositoryCacheFiles;
          vendorRepos =
            acc.vendorRepos
            // lib.optionalAttrs (!spec.needsBazelVendor && spec.repositoryContents != null) {
              ${name} = spec.repositoryContents;
            };
          reposToMaterialize = acc.reposToMaterialize ++ lib.optional spec.needsBazelVendor name;
        }
      )
      {
        repositoryCacheFiles = baseRepositoryCacheFiles;
        vendorRepos = baseVendorRepos;
        reposToMaterialize = [ ];
      }
      repoFetchSpecs;

  nextRepositoryCache = mkRepositoryCache "bzlmod-stage2-next-repo-cache" materializeParams.repositoryCacheFiles;
  interimVendorDir = mkVendorDir {
    inherit pkgs;
    name = "bzlmod-stage2-interim-vendor-dir";
    repos = materializeParams.vendorRepos;
  };
  newVendorRepos = lib.genAttrs materializeParams.reposToMaterialize (
    canonicalName:
    materializeVendorDir {
      inherit
        startupArgs
        commonArgs
        pkgs
        src
        bazel
        nativeBuildInputs
        repoHashes
        ;

      inherit canonicalName;
      repositoryCache = nextRepositoryCache;
      vendorDir = interimVendorDir;
    }
  );
in
{
  repositoryCache = nextRepositoryCache;
  repositoryCacheFiles = materializeParams.repositoryCacheFiles;
  vendorRepos = materializeParams.vendorRepos // newVendorRepos;
}
