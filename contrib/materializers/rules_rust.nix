# Materializer bundle for `rules_rust` (`crate_universe`).
#
# `rules_rust`'s `crate_universe` module extension downloads a prebuilt
# `cargo-bazel` binary during module extension evaluation (which is marked
# `reproducible = True` and therefore not cached in `MODULE.bazel.lock`).
#
# Providing `rulesRustVersion` (or `cargoBazelUrl`) and `cargoBazelSha256`
# (lowercase hex sha256, as found in `rules_rust`'s
# `crate_universe/private/urls.bzl`) pre-fetches `cargo-bazel` with
# `pkgs.fetchurl` and configures `CARGO_BAZEL_GENERATOR_URL` /
# `CARGO_BAZEL_GENERATOR_SHA256` via `--repo_env` so `crate_universe` can
# evaluate completely offline inside Nix build sandboxes.
{ lib }:
let
  hostTripleFor =
    system:
    {
      x86_64-linux = "x86_64-unknown-linux-musl";
      aarch64-linux = "aarch64-unknown-linux-musl";
      x86_64-darwin = "x86_64-apple-darwin";
      aarch64-darwin = "aarch64-apple-darwin";
    }
    .${system} or (throw "contrib.materializers.rules_rust: unsupported host system '${system}'");

  mkCargoBazelArgs =
    {
      rulesRustVersion ? null,
      cargoBazelUrl ? null,
      cargoBazelSha256 ? null,
    }:
    {
      pkgs,
      ...
    }:
    if cargoBazelSha256 == null then
      [ ]
    else
      let
        inherit (pkgs.stdenv.buildPlatform) system;
        sha256 =
          if builtins.isAttrs cargoBazelSha256 then
            cargoBazelSha256.${system}
              or (throw "contrib.materializers.rules_rust: missing cargoBazelSha256 for '${system}'")
          else
            cargoBazelSha256;
        url =
          if cargoBazelUrl != null then
            if builtins.isAttrs cargoBazelUrl then cargoBazelUrl.${system} else cargoBazelUrl
          else if rulesRustVersion != null then
            "https://github.com/bazelbuild/rules_rust/releases/download/${rulesRustVersion}/cargo-bazel-${hostTripleFor system}"
          else
            throw "contrib.materializers.rules_rust: specify either rulesRustVersion or cargoBazelUrl when cargoBazelSha256 is set";
        cargoBazel = pkgs.fetchurl {
          inherit url sha256;
        };
      in
      [
        "--repo_env=CARGO_BAZEL_GENERATOR_URL=file://${cargoBazel}"
        "--repo_env=CARGO_BAZEL_GENERATOR_SHA256=${sha256}"
      ];

  mkBundle =
    args:
    let
      bazelCommonArgs = mkCargoBazelArgs args;
    in
    [
      {
        matchers = [ ];
        materialize = _: null;
        inherit bazelCommonArgs;
      }
    ];
in
mkBundle
