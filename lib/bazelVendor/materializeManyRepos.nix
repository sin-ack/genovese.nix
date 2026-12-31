# Given a list of canonical repo names to materialize, on top of the given
# base repository cache and vendor repos, first materialize any Nix-based
# repos, then dispatch `materializeVendorDirs` for all remaining specs
# needing Bazel vendoring.
{
  lib,
  mkRepositoryCache,
  mkVendorDir,
  materializeVendorDirs,
}:
{
  # --- Dependencies ---
  startupArgs,
  commonArgs,
  pkgs,
  src,
  bazel,
  nativeBuildInputs,
  # --- Arguments ---
  # Canonical names of repositories to be vendored.
  canonicalNames,
  # Hashes for specific repositories.  This enables those specific repos to
  # be FODs.
  #
  # Repositories specified here will be vendored individually instead of
  # as part of a batch.
  repoHashes,
  # Files that should be part of the repository cache when the materialization
  # is started.  These are combined with the repository cache files from
  # materialization specs before materialization is started.
  baseRepositoryCacheFiles,
  # Vendor repos that should be part of the vendor directory when the
  # materalization is started.
  baseVendorRepos,
  # Vendor repo batches that should be part of the vendor directory when the
  # materialization is started.  Individual repository contents are added on top
  # from materialization specs before materialization is started.
  baseVendorRepoBatches,
  # An attrset representing the unique non-FOD canonical names that have been
  # batch-materialized so far.
  baseBatchedRepoNames,
  # An attrset mapping canonical repository names to materialization specs.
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
            // lib.optionalAttrs (!spec.needsBazelVendor) { ${name} = spec.repositoryContents; };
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
in
if materializeParams.reposToMaterialize == [ ] then
  # Nothing to materialize.
  {
    repositoryCache = nextRepositoryCache;
    inherit (materializeParams) repositoryCacheFiles vendorRepos;
    vendorRepoBatches = baseVendorRepoBatches;
    batchedRepoNames = baseBatchedRepoNames;
  }
else
  let

    interimVendorDir = mkVendorDir {
      inherit pkgs;
      name = "bzlmod-stage2-interim-vendor-dir";
      batches = baseVendorRepoBatches;
      repos = materializeParams.vendorRepos;
    };

    result = materializeVendorDirs {
      inherit
        startupArgs
        commonArgs
        pkgs
        src
        bazel
        nativeBuildInputs
        ;

      inherit repoHashes;

      canonicalNames = materializeParams.reposToMaterialize;
      repositoryCache = nextRepositoryCache;
      vendorDir = interimVendorDir;
    };
  in
  {
    repositoryCache = nextRepositoryCache;
    inherit (materializeParams) repositoryCacheFiles;
    vendorRepos = materializeParams.vendorRepos // result.vendorRepos;
    vendorRepoBatches = baseVendorRepoBatches ++ [ result.vendorRepoBatch ];
    batchedRepoNames = baseBatchedRepoNames // result.batchedRepoNames;
  }
