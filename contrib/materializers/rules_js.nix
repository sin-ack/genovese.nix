# Materializers for `aspect_rules_js` (`npm_import_rule`).
#
# - `npm_import_rule`: Pre-warms Bazel's repository cache with the npm package
#   tarball (using its URL and SRI integrity hash, typically sha512) so that
#   `bazel vendor` can extract and generate the package's `BUILD.bazel` files
#   offline without needing `repoHashes` entries for every npm package.
{ lib }:
{ }:
let
  npmImport = {
    matchers = [
      {
        label = "@@aspect_rules_js+//npm/private:npm_import.bzl";
        rule = "npm_import_rule";
      }
      {
        label = "@@rules_js+//npm/private:npm_import.bzl";
        rule = "npm_import_rule";
      }
    ];

    materialize =
      {
        fetchurl,
        getStringAttr,
        getStringListAttr,
        ...
      }:
      let
        url = getStringAttr "url";
        urls =
          let
            u = getStringListAttr "urls";
          in
          if u != [ ] then u else lib.optional (url != "") url;
        integrity = getStringAttr "integrity";

        pkgDrv =
          if urls != [ ] && integrity != "" then
            fetchurl {
              inherit urls;
              hash = integrity;
            }
          else
            null;
      in
      {
        needsBazelVendor = true;
        repositoryContents = null;
        repositoryCacheFiles = lib.optional (pkgDrv != null) pkgDrv;
      };
  };
in
[
  npmImport
]
