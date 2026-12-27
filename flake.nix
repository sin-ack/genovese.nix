{
  description = "Fresh, unadulterated Bazel right in your Nix!";

  outputs =
    { self, ... }@args:
    let
      inputs = (import ./.tack) {
        overrides = args.tackOverrides or { };
        flakeInputs = args;
      };
      inherit (inputs.nixpkgs) lib;

      buildSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllBuildSystems = lib.genAttrs buildSystems;

      pkgsForBuild = forAllBuildSystems (
        buildSystem:
        import inputs.nixpkgs {
          localSystem = buildSystem;
        }
      );

      genovese = import ./. {
        inherit lib;
        inherit (inputs) fenix crane;
      };
    in
    {
      inherit (genovese) versions lib contrib;

      # For convenience, this library also exports all the Bazel versions it
      # knows about as ready-to-use derivations.  It is however still recommended
      # to use `lib.bazelBuild`, `lib.bazelTest`, etc. instead of invoking the
      # Bazel derivations directly as they provide a more Nix-friendly interface
      # for configuring your Bazel builds.
      packages = forAllBuildSystems (buildSystem: genovese.mkPackages pkgsForBuild.${buildSystem});

      formatter = forAllBuildSystems (buildSystem: pkgsForBuild.${buildSystem}.nixfmt-tree);

      checks = forAllBuildSystems (
        buildSystem:
        let
          pkgs = pkgsForBuild.${buildSystem};
          gitignoreSrc = import inputs.gitignoreSrc { inherit (pkgs) lib; };
        in
        lib.concatMapAttrs (
          majorVersion: fullVersion:
          let
            suite = import ./tests {
              inherit pkgs majorVersion;
              inherit (gitignoreSrc) gitignoreSource;
              inherit (genovese) contrib;
              genovese = genovese.fromBazelVersion fullVersion;
            };
          in
          lib.mapAttrs' (name: value: lib.nameValuePair "bazel${majorVersion}-${name}" value) suite
        ) genovese.versions.latest
      );

      e2e = forAllBuildSystems (
        buildSystem:
        import ./e2e {
          pkgs = pkgsForBuild.${buildSystem};
          genovese = genovese.lib;
        }
      );

      devShells = forAllBuildSystems (
        buildSystem:
        let
          pkgs = pkgsForBuild.${buildSystem};
          tack = inputs.tack.packages.${buildSystem}.default;

          rustToolchain =
            with inputs.fenix.packages.${pkgs.stdenv.buildPlatform.system};
            combine [
              latest.cargo
              latest.rustc
              latest.clippy
              latest.rust-analyzer
              latest.rustfmt
              latest.rust-src
            ];
        in
        {
          default = pkgs.mkShell {
            packages = [
              (genovese.lib.bazelFor pkgs)
              tack
              rustToolchain
            ];
          };
        }
      );
    };
}
