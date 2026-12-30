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
// pkgs.lib.optionalAttrs pkgs.stdenv.buildPlatform.isLinux {
  # Regression test for issue #1 (minimized from metalbear-co/mirrord's flake.nix):
  # using `unhermeticNativeBuildInputs` with `bazel-env` / `bazelFor` outside a Nix
  # build sandbox on NixOS (where `/usr` is read-only and only contains `/usr/bin`,
  # and `NIX_BUILD_TOP` is unset).
  unhermetic-env-fhs-host =
    let
      configured = genovese.configure {
        unhermeticNativeBuildInputs =
          pkgs: with pkgs; [
            stdenv.cc.cc.lib
            zlib
            git
            icu
          ];
      };
      bazel = configured.lib.bazelFor pkgs;
      bazelEnv = configured.lib.mkBazelEnv {
        inherit pkgs;
        inherit (bazel) version;
      };
      inherit (pkgs.stdenv.buildPlatform) libDir;
      # Simulate a prebuilt FHS binary (standard FHS dynamic loader, no Nix RPATH)
      # linked against libstdc++ and zlib, and dlopen-ing ICU (like rules_powershell).
      fhsProbe =
        pkgs.runCommand "issue1-fhs-probe"
          {
            nativeBuildInputs = [
              pkgs.stdenv.cc
              pkgs.patchelf
            ];
            buildInputs = [ pkgs.zlib ];
          }
          ''
            cat > probe.cpp <<'CPP'
            #include <dlfcn.h>
            #include <iostream>
            #include <zlib.h>
            int main() {
              std::cout << "zlib=" << zlibVersion() << std::endl;
              void *h = dlopen("libicuuc.so", RTLD_NOW);
              if (!h) {
                std::cerr << "dlopen(libicuuc.so) failed: " << dlerror() << std::endl;
                return 1;
              }
              std::cout << "icu=ok" << std::endl;
              dlclose(h);
              return 0;
            }
            CPP
            $CXX probe.cpp -lz -ldl -o "$out"
            loader="/${libDir}/$(basename "$(cat ${pkgs.stdenv.cc}/nix-support/dynamic-linker)")"
            patchelf --set-interpreter "$loader" --remove-rpath "$out"
          '';
    in
    pkgs.runCommand "unhermetic-env-fhs-host-bazel${majorVersion}"
      {
        nativeBuildInputs = [ pkgs.bubblewrap ];
      }
      ''
        # Simulate a NixOS host root outside a Nix build sandbox:
        # - /etc/NIXOS exists
        # - /usr exists and is read-only, containing only /usr/bin
        # - /${libDir} exists (read-only)
        # - NIX_BUILD_TOP is unset (as in an interactive devShell)
        mkdir -p fake-root/usr/bin "fake-root/${libDir}" fake-root/etc fake-root/bin
        cp -a /etc/* fake-root/etc/ 2>/dev/null || true
        touch fake-root/etc/NIXOS
        ln -s ${pkgs.bash}/bin/sh fake-root/bin/sh
        chmod -R a-w fake-root/usr "fake-root/${libDir}" fake-root/bin

        bwrap \
          --ro-bind /nix /nix \
          --dev-bind /dev /dev \
          --proc /proc \
          --bind /tmp /tmp \
          --bind "$PWD" "$PWD" \
          --ro-bind "$PWD/fake-root/bin" /bin \
          --ro-bind "$PWD/fake-root/usr" /usr \
          --ro-bind "$PWD/fake-root/${libDir}" "/${libDir}" \
          --bind "$PWD/fake-root/etc" /etc \
          --unsetenv NIX_BUILD_TOP \
          --chdir "$PWD" \
          -- \
          ${pkgs.lib.getExe bazelEnv} bash -c '
            set -euo pipefail
            PATH=/bin:/usr/bin:/usr/local/bin git --version
            ${fhsProbe}
            test -e /usr/lib/libz.so.1
            test -e /usr/lib/libicuuc.so
            test -e /usr/lib/libstdc++.so.6
            ${pkgs.lib.getExe bazel} --version
          '

        touch "$out"
      '';
}
