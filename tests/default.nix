{
  pkgs,
  genovese,
  gitignoreSource,
  majorVersion,
}:
let
  mkWorkspaceSrc =
    name: workspace:
    let
      raw = gitignoreSource workspace;
    in
    pkgs.runCommand "genovese-test-src-${name}-bazel${majorVersion}" { } ''
      cp -r "${raw}" "$out"
      chmod -R u+w "$out"
      cp "$out/MODULE.bazel.lock.${majorVersion}" "$out/MODULE.bazel.lock"
      rm -f "$out"/MODULE.bazel.lock.*
    '';

  mkBazelTest =
    {
      name,
      workspace,
      targets,
      repoHashes ? { },
    }:
    let
      src = mkWorkspaceSrc name workspace;
    in
    genovese.bazelTest {
      inherit
        pkgs
        name
        targets
        src
        ;
      vendorDir = genovese.bazelVendor {
        inherit pkgs src repoHashes;
      };
    };

  mkBazelRunTest =
    {
      name,
      workspace,
      target,
      args ? [ ],
    }:
    let
      src = mkWorkspaceSrc name workspace;
    in
    genovese.bazelRun {
      inherit
        pkgs
        name
        target
        args
        src
        ;
      vendorDir = genovese.bazelVendor {
        inherit pkgs src;
      };
    };
in
{
  copies-runfiles = mkBazelRunTest {
    name = "copies-runfiles";
    workspace = ./copies-runfiles;
    target = "//:hello";
  };

  bcr-patches-and-overlays = mkBazelTest {
    name = "bcr-patches-and-overlays";
    workspace = ./bcr-patches-and-overlays;
    targets = [ "//:verify" ];
  };

  git-override = mkBazelTest {
    name = "git-override";
    workspace = ./git-override;
    targets = [ "//:verify" ];
  };

  transitive-override = mkBazelTest {
    name = "transitive-override";
    workspace = ./transitive-override;
    targets = [ "//:verify" ];
  };

  use-repo-rule-http-archive = mkBazelTest {
    name = "use-repo-rule-http-archive";
    workspace = ./use-repo-rule-http-archive;
    targets = [ "//:verify" ];
  };

  cascading-reproducible-extensions = mkBazelTest {
    name = "cascading-reproducible-extensions";
    workspace = ./cascading-reproducible-extensions;
    targets = [ "//:verify" ];
    # Bazel 8's `BazelModuleInspectorFunction` aborts `mod show_repo` when any
    # extension fails to load a `.bzl` file from an unmaterialized repo (fixed
    # in Bazel 9), so on Bazel 8 `ext_b_skylib` falls back to `repoHashes`.
    repoHashes = pkgs.lib.optionalAttrs (majorVersion == "8") {
      "+ext_b+ext_b_skylib" = "sha256-bl+0lW7w/EpAPt7kfIYogU1t0w/3lx2YymaqWuvewOw=";
    };
  };

  custom-repo-rule-dependency = mkBazelTest {
    name = "custom-repo-rule-dependency";
    workspace = ./custom-repo-rule-dependency;
    targets = [ "//:verify" ];
  };
}
