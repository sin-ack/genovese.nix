# Build a lightweight sandbox which supports running Bazel, its toolchains and
# its build outputs.
#
# This is meant as a very lightweight sandbox, layering only the absolute
# minimum required by Bazel itself and exposing the host filesystem otherwise.
# buildFHSEnv does too much for Bazel's needs and ends up messing with things
# like /tmp which is undesirable.
#
# The following is provided in the sandbox:
# - Hermetic versions of native libraries required by Bazel and its bundled JDK,
#   built against an older version of glibc to maximize compatibility with
#   host systems that will run Bazel.
# - (On NixOS only) Some coreutils + bash executables in the Bazel-expected
#   locations so that linux-sandbox and the (currently non-hermetic) test
#   setup scripts work.
# - (On NixOS only) A glibc + the corresponding dynamic loader in the regular
#   FHS locations so that Bazel and its toolchains can run without issues.
#   A "container-init" binary is used, like in buildFHSEnv, to set up the linker
#   cache and a few other things before exec'ing into Bazel.
{
  mkContainerInit,
  mkBazelRuntimeLibraries,
}:
{
  # Nixpkgs instantiated for the local system.  This should be compatible with
  # the platform of the Bazel executable that will be run inside.
  pkgs,
  # The version of Bazel being downloaded.  Based on the version given, some
  # tweaks may be applied to the resulting derivation to increase compatibility
  # and hermeticity.
  version,
}:
let
  isSupportedPlatform = pkgs.stdenv.buildPlatform.isLinux;
in
if !isSupportedPlatform then
  throw ''
    Unsupported platform: ${pkgs.stdenv.buildPlatform.system}

    The Bazel sandbox is currently only supported on Linux.  If you believe your
    platform should be supported, please file a bug.
  ''
else
  let
    # This can end up differing between architectures.
    inherit (pkgs.stdenv.buildPlatform) libDir;

    containerInit = mkContainerInit { inherit pkgs; };
    runtimeLibraries = mkBazelRuntimeLibraries { inherit pkgs; };

    # Bazel's test runner unfortunately currently assumes a bunch of tools
    # are available on PATH, even with --incompatible_strict_action_env.  Until
    # a fully-hermetic test runner is implemented, we provide the set of tools
    # needed so that `bazel test` works correctly (otherwise you get bizarre
    # errors and test failures).
    testRunnerTools = pkgs.buildEnv {
      name = "bazel-test-runner-tools";
      paths = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gawk
        pkgs.gnused
        pkgs.gnugrep
        # ps and pgrep, to kill leftover processes of timed-out tests.
        pkgs.procps
        pkgs.file
        pkgs.zip
      ];
      pathsToLink = [ "/bin" ];
    };

    bashShim =
      pkgs.runCommandCC "bazel-bash-shim"
        {
          buildInputs = [ pkgs.stdenv.cc.libc.static ];
        }
        ''
          $CC -static -Os -s -DREAL_BASH='"${pkgs.bash}/bin/bash"' -o $out ${./bash-shim.c}
        '';

    binShims = pkgs.linkFarm "bazel-bin-shims" [
      {
        name = "bash";
        path = "${bashShim}";
      }
      {
        name = "true";
        path = "${pkgs.coreutils}/bin/true";
      }
    ];

    zdotdir = pkgs.writeTextDir ".zshenv" (builtins.readFile ./prompt/zshenv);

    # The entrypoint that executes inside the sandbox.
    entrypoint =
      pkgs.writeShellScript "bazel-init"
        # bash
        ''
          export IN_BAZEL_ENV=1

          # The Bazel server process forks the first time we invoke a non-batch
          # command from the client, which means that exiting the sandbox will
          # not cause the Bazel server to exit.  If the sandbox changes in the
          # meantime, we can end up using the server inside the old version of the
          # sandbox which causes goofy errors.  To prevent this, we stamp the
          # binary using startup options (which always force Bazel to restart if
          # they differ).
          bazelrc=/etc/bazel.bazelrc
          hostBazelrc=""
          if [[ -e $bazelrc ]]; then
            hostBazelrc="$(<"$bazelrc")"$'\n'
            # The host's file is not writable by us, but we may replace it.
            rm -f "$bazelrc"
          fi
          printf '%sstartup --host_jvm_args=-Dgenovese.bazel_env=%s\n' \
            "$hostBazelrc" "$GENOVESE_BAZEL_ENV" >"$bazelrc"

          unset bazelrc hostBazelrc
          # If a command is given just execute the command directly.
          if (( $# > 0 )); then
            exec "$@"
          fi

          # Try to launch the user's default shell instead, since the user gave
          # no args.
          passwdEntry="$(${pkgs.getent}/bin/getent passwd "$UID" || true)"
          userShell="''${passwdEntry##*:}"
          if [[ -z "$passwdEntry" || ! -x "$userShell" ]]; then
            userShell="''${SHELL:-${pkgs.bashInteractive}/bin/bash}"
          fi

          # Prefix the prompt with "(bazel-env) " after the regular profile/rc
          # files run so that the user knows they're inside the sandbox.
          case "''${userShell##*/}" in
            zsh)
              if [[ -n "''${ZDOTDIR+x}" ]]; then
                export GENOVESE_BAZEL_ENV_ZDOTDIR="$ZDOTDIR"
              fi
              export ZDOTDIR=${zdotdir}
              exec "$userShell"
              ;;
            bash)
              exec "$userShell" --rcfile ${./prompt/bashrc}
              ;;
            *)
              exec "$userShell"
              ;;
          esac
        '';
  in
  pkgs.writeShellApplication {
    name = "bazel-env";

    runtimeInputs = [
      pkgs.coreutils
      pkgs.bubblewrap
    ];

    text =
      # bash
      ''
        set -euo pipefail

        envId="$(realpath "''${BASH_SOURCE[0]}")"

        # Inside a Nix build sandbox, / is read-only so bwrap cannot create
        # new top-level mount points like /lib64 or /usr.  Assemble a fresh
        # root from whatever Nix mounts in the build sandbox instead, so that
        # we can later mount things on top (for our shims/required tooling
        # etc.).
        rootMountArgs=(--dev-bind / /)
        if [[ -n "''${NIX_BUILD_TOP:-}" ]]; then
          rootMountArgs=()
          for entry in /*; do
            case "$entry" in
              /dev) rootMountArgs+=(--dev-bind /dev /dev) ;;
              /proc) rootMountArgs+=(--proc /proc) ;;
              *) rootMountArgs+=(--bind "$entry" "$entry") ;;
            esac
          done
        fi

        # Bazel (including `bazel run`) expects /bin/bash even on NixOS.
        # Leave the host's /bin/bash untouched on other Linux distributions.
        # TODO: Maybe instead re-configure Bazel's shell launcher?
        #
        # Bazel's linux-sandbox also uses /bin/true as a check for whether the
        # sandbox is sane for some unfathomable reason, instead of just
        # doing the safe thing of re-exec'ing itself, so we must include
        # a /bin/true as well.  Otherwise, linux-sandbox silently fails and
        # Bazel falls back to processwrapper-sandbox.
        binDir=/bin
        [[ -e /bin ]] && binDir="$(realpath /bin)"

        bashMountArgs=()
        if [[ "$binDir" != /usr/bin && ( ! -e /bin/bash || ! -e /bin/true ) ]]; then
          # Unlike the above hack, interestingly, /bin/sh is mounted in the
          # build sandbox in a way that blows up if bwrap tries to overlay
          # things on top, so we build it from scratch (and add the sandbox's
          # /bin/sh in just in case).
          if [[ -n "''${NIX_BUILD_TOP:-}" ]]; then
            bashMountArgs=(--tmpfs "$binDir")
            [[ -e "$binDir/sh" ]] && bashMountArgs+=(--ro-bind "$binDir/sh" "$binDir/sh")
          else
            bashMountArgs=(--overlay-src "$binDir" --tmp-overlay "$binDir")
          fi
          [[ -e "$binDir/bash" ]] || bashMountArgs+=(--ro-bind ${bashShim} "$binDir/bash")
          [[ -e "$binDir/true" ]] || bashMountArgs+=(--ro-bind ${pkgs.coreutils}/bin/true "$binDir/true")
        fi

        # Bazel assumes a Regular Linux System™ which ought to contain a
        # dynamic linker and glibc at the expected paths.  NixOS doesn't have
        # either (the former usually being replaced with stub-ld).  Instead,
        # we provide a NixOS glibc inside the sandbox.
        #
        # Q: Why not just patchelf the Bazel binary?
        # A: The problem doesn't end with Bazel.  Any hermetic toolchains
        #    downloaded will suffer from the exact same issue because they
        #    don't expect such a hostile environment either.  By providing
        #    at least a glibc we ensure that any sane toolchain will keep
        #    working.
        glibcMountArgs=()
        containerInitArgs=(--host-glibc)
        if [[ -e /etc/NIXOS || -n "''${NIX_BUILD_TOP:-}" ]]; then
          glibcMountArgs=(
            --overlay-src ${pkgs.glibc}/etc
            --tmp-overlay ${pkgs.glibc}/etc
            --symlink /etc/ld.so.conf ${pkgs.glibc}/etc/ld.so.conf
            --symlink /etc/ld.so.cache ${pkgs.glibc}/etc/ld.so.cache
          )
          [[ -d /${libDir} ]] && glibcMountArgs+=(--overlay-src /${libDir})
          glibcMountArgs+=(
            --overlay-src ${pkgs.glibc.out}/lib
            --overlay-src ${runtimeLibraries}/lib
            --ro-overlay /${libDir}
          )
          containerInitArgs=(${pkgs.glibc.bin}/bin/ldconfig /${libDir})
        else
          export LD_LIBRARY_PATH="${runtimeLibraries}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        fi

        usrBinMountArgs=(--ro-bind ${testRunnerTools}/bin /usr/bin)
        if [[ -d /usr/bin ]]; then
          usrBinMountArgs=(
            --overlay-src ${testRunnerTools}/bin
            --overlay-src /usr/bin
          )
          if [[ "$binDir" == /usr/bin ]]; then
            # On usr-merged systems (/bin symlinked to usr/bin), bwrap croaks
            # when attempting to mount directly onto the /bin symlink.  Instead,
            # add our /bin shim layers onto /usr/bin, AFTER the host directory
            # (so host binaries still take precedence).
            usrBinMountArgs+=(--overlay-src ${binShims})
          fi
          usrBinMountArgs+=(--ro-overlay /usr/bin)
        fi

        # The bwrap we launch is part of the Unix process group that the
        # foreground process (bazel, or its currently-run binary when
        # `bazel run` is invoked) is also a part of.  When the user issues
        # a Ctrl+C, Ctrl+\ or closes the terminal (so SIGINT, SIGQUIT and
        # SIGHUP respectively), bwrap also gets that signal.  We configure
        # bwrap with --die-with-parent (as it ought to be) which means that
        # it will immediately kill its children.
        #
        # If, say, a `bazel test` has some cleanup it must do (some
        # unfortunate tests have to do this because e.g. they talk with
        # Docker, or launch service processes), the SIGKILL sent by bwrap
        # would immediately kill it and thus also the test binary before it
        # can perform its cleanup.  To prevent this, prevent bwrap itself from
        # receiving the signals listed above, and restore the signals in
        # container-init so that bazel itself still receives them.
        restoreSignals=()
        for signal in HUP INT QUIT; do
          if [[ -z "$(trap -p "$signal")" ]]; then
            restoreSignals+=("$(kill -l "$signal")")
          fi
        done
        export GENOVESE_BAZEL_ENV_RESTORE_SIGNALS="''${restoreSignals[*]}"
        trap "" HUP INT QUIT

        etcMountArgs=(--overlay-src /etc --tmp-overlay /etc)
        if [[ -n "''${NIX_BUILD_TOP:-}" ]]; then
          # Inside a Nix build sandbox, and especially in FODs where Nix
          # bind-mounts /etc/resolv.conf, /etc/hosts, and so on onto /etc,
          # bwrap's `--tmp-overlay /etc` fails with EINVAL and even without
          # that, would obscure submounts anyway.  Mount a fresh writable tmpfs
          # on /etc and bind each existing entry inside it instead.
          etcMountArgs=(--tmpfs /etc)
          shopt -s nullglob dotglob
          for entry in /etc/*; do
            etcMountArgs+=(--ro-bind "$entry" "$entry")
          done
          shopt -u nullglob dotglob
        fi

        # Finally, actually execute the sandbox.
        exec bwrap \
          "''${rootMountArgs[@]}" \
          --setenv GENOVESE_BAZEL_ENV "$envId" \
          "''${bashMountArgs[@]}" \
          --die-with-parent \
          --chdir "$PWD" \
          "''${etcMountArgs[@]}" \
          "''${glibcMountArgs[@]}" \
          "''${usrBinMountArgs[@]}" \
          ${containerInit} \
          "''${containerInitArgs[@]}" \
          ${entrypoint} \
          "$@"
      '';

    meta = {
      description = "Lightweight sandbox that enables running Bazel and its outputs";
      homepage = "https://github.com/sin-ack/genovese.nix";
      platforms = pkgs.lib.platforms.linux;
    };
  }
