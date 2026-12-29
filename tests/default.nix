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
      materializers ? [ ],
    }:
    let
      src = mkWorkspaceSrc name workspace;
    in
    genovese.lib.bazelTest {
      inherit
        pkgs
        name
        targets
        src
        ;
      vendorDir = genovese.lib.bazelVendor {
        inherit
          pkgs
          src
          repoHashes
          materializers
          ;
      };
    };

  mkBazelBuildTest =
    {
      name,
      workspace,
      target,
    }:
    let
      src = mkWorkspaceSrc name workspace;
    in
    genovese.lib.bazelBuild {
      inherit
        pkgs
        name
        target
        src
        ;
      vendorDir = genovese.lib.bazelVendor {
        inherit pkgs src;
        targets = [ target ];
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
    genovese.lib.bazelRun {
      inherit
        pkgs
        name
        target
        args
        src
        ;
      vendorDir = genovese.lib.bazelVendor {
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

  no-boundary-archive = mkBazelBuildTest {
    name = "no-boundary-archive";
    workspace = ./no-boundary-archive;
    target = "//:artifact";
  };

  workspace-rc-and-unused-ext = mkBazelTest {
    name = "workspace-rc-and-unused-ext";
    workspace = ./workspace-rc-and-unused-ext;
    targets = [ "//:verify" ];
  };

  fod-repo-hashes = mkBazelTest {
    name = "fod-repo-hashes";
    workspace = ./fod-repo-hashes;
    targets = [ "//:verify" ];
    repoHashes = {
      "+opaque_ext+opaque_repo" = "sha256-IG5An4IHIPVm5ug04wP8DJCkeDAExrcTT9DmSPbPEd0=";
    };
  };

  git-override-default-patch-strip = mkBazelTest {
    name = "git-override-default-patch-strip";
    workspace = ./git-override-default-patch-strip;
    targets = [ "//:verify" ];
  };
}
// pkgs.lib.optionalAttrs (pkgs.lib.versionAtLeast majorVersion "9") {
  contrib-rules-rs = mkBazelTest {
    name = "contrib-rules-rs";
    workspace = ./contrib-rules-rs;
    targets = [ "//:verify" ];
    materializers = [
      (genovese.contrib.materializers.rules_rs { })
    ];
  };
}
