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
  unhermeticNativeBuildInputs,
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
        name = "bin/bash";
        path = "${bashShim}";
      }
      {
        name = "bin/true";
        path = "${pkgs.coreutils}/bin/true";
      }
    ];

    # Collecting everything into a super-env then mounting individual dirs
    # independently doesn't work when the parent directory is owned by someone
    # else.  In our case, NixOS /usr only has bin/env and nothing else, so
    # naively trying to mount /usr/include fails with a permission error.
    #
    # To work around this, we bunch up everything we will mount by top-level
    # dirs (/usr, /etc) and mount that way.
    usrEnv = pkgs.buildEnv {
      name = "bazel-unhermetic-usr-env";
      paths = [
        (pkgs.lib.hiPrio binShims)
      ]
      ++ (unhermeticNativeBuildInputs pkgs)
      ++ [
        (pkgs.lib.lowPrio testRunnerTools)
      ];
      pathsToLink = [
        "/bin"
        "/include"
        "/lib"
      ];
      extraOutputsToInstall = [
        "bin"
        "dev"
        "lib"
        "out"
      ];
    };

    # Nix build sandboxes do not provide /etc/os-release, which some Bazel
    # repository rules (such as toolchains_llvm) read unconditionally on Linux.
    # Because etcEnv is layered below the host's /etc, this is only visible when
    # /etc/os-release is absent.
    fallbackOsRelease = pkgs.writeTextDir "etc/os-release" ''
      NAME="Nix"
      ID=nixos
    '';

    etcEnv = pkgs.buildEnv {
      name = "bazel-unhermetic-etc-env";
      paths = (unhermeticNativeBuildInputs pkgs) ++ [
        (pkgs.lib.lowPrio fallbackOsRelease)
      ];
      pathsToLink = [ "/etc" ];
      extraOutputsToInstall = [ "out" ];
    };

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

        # --- Two-phase mount planner ---
        # Phase 1 registers logical destinations and their fallback layers
        # (all placed below the host directory, if one exists).  Phase 2
        # compiles the plan into bwrap arguments, handling symlink/usr-merge
        # coalescing, read-only vs. writable overlays, single-layer binds, and
        # Nix build sandbox submount fallbacks in one place.
        declare -A layerMap=()
        declare -A writableMap=()
        declare -A rootBindMap=()
        declare -A plannedDest=()

        canonical_dest() {
          realpath -m "$1"
        }

        add_layer() {
          local dest src existing line
          dest="$(canonical_dest "$1")"
          src="$2"
          [[ -d "$src" ]] || return 0
          plannedDest["$dest"]=1
          existing="''${layerMap[$dest]:-}"
          while IFS= read -r line; do
            [[ "$line" == "$src" ]] && return 0
          done <<< "$existing"
          if [[ -n "$existing" ]]; then
            layerMap["$dest"]="$existing"$'\n'"$src"
          else
            layerMap["$dest"]="$src"
          fi
        }

        mark_writable() {
          local dest
          dest="$(canonical_dest "$1")"
          plannedDest["$dest"]=1
          writableMap["$dest"]=1
        }

        # Recursively merge multiple layers onto a tmpfs mount using --ro-bind
        # for leaf entries (files, symlinks, or single-layer directories) and
        # recursing only when multiple layers provide a directory at the same
        # path.
        merge_into_tmpfs() {
          local dest="$1"
          shift
          local layers=("$@")

          local -A entryLayers=()
          local -A entryIsDir=()
          local -a entryOrder=()
          local layer entry name

          shopt -s nullglob dotglob
          for layer in "''${layers[@]}"; do
            for entry in "$layer"/*; do
              name="''${entry##*/}"
              if [[ -z "''${entryLayers[$name]:-}" ]]; then
                entryOrder+=("$name")
                entryLayers["$name"]="$entry"
                if [[ ! -L "$entry" && -d "$entry" ]]; then
                  entryIsDir["$name"]=1
                else
                  entryIsDir["$name"]=0
                fi
              elif [[ "''${entryIsDir[$name]}" == 1 && -d "$entry" ]]; then
                entryLayers["$name"]+=$'\n'"$entry"
              fi
            done
          done
          shopt -u nullglob dotglob

          local -a sublayers=()
          for name in "''${entryOrder[@]}"; do
            mapfile -t sublayers <<< "''${entryLayers[$name]}"
            if (( ''${#sublayers[@]} == 1 )); then
              mountArgs+=(--ro-bind "''${sublayers[0]}" "$dest/$name")
            else
              mountArgs+=(--dir "$dest/$name")
              merge_into_tmpfs "$dest/$name" "''${sublayers[@]}"
            fi
          done
        }

        # --- Phase 1: Register mounts ---

        mountArgs=()
        if [[ -n "''${NIX_BUILD_TOP:-}" ]]; then
          # Inside a Nix build sandbox, / is read-only so bwrap cannot create
          # new top-level mount points like /lib64 or /usr.  Register each
          # existing /* entry as a tentative root bind; entries that receive
          # extra layers or are marked writable (like /bin and /etc) will
          # automatically promote to merged mounts in Phase 2.
          for entry in /*; do
            plannedDest["$entry"]=1
            case "$entry" in
              /dev) rootBindMap["$entry"]=dev-bind ;;
              /proc) rootBindMap["$entry"]=proc ;;
              *) rootBindMap["$entry"]=bind ;;
            esac
          done
        else
          mountArgs+=(--dev-bind / /)
        fi

        # /etc must be writable for /etc/bazel.bazelrc (and /etc/ld.so.* on NixOS).
        mark_writable /etc
        add_layer /etc ${etcEnv}/etc

        # Overlay /usr with our FHS environment (bin, include, lib) below the
        # host's /usr.  On usr-merged systems (/bin -> /usr/bin), this also
        # provides /bin/bash and /bin/true below host binaries automatically.
        add_layer /usr ${usrEnv}

        # Bazel (including `bazel run`) expects /bin/bash even on NixOS.
        # Leave the host's /bin/bash untouched on other Linux distributions.
        # TODO: Maybe instead re-configure Bazel's shell launcher?
        #
        # Bazel's linux-sandbox also uses /bin/true as a check for whether the
        # sandbox is sane for some unfathomable reason, instead of just
        # doing the safe thing of re-exec'ing itself, so we must include
        # a /bin/true as well.  Otherwise, linux-sandbox silently fails and
        # Bazel falls back to processwrapper-sandbox.
        if [[ "$(canonical_dest /bin)" != /usr/bin ]]; then
          add_layer /bin ${binShims}/bin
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
        postMountArgs=()
        containerInitArgs=(--host-glibc)
        if [[ -e /etc/NIXOS || -n "''${NIX_BUILD_TOP:-}" ]]; then
          mark_writable ${pkgs.glibc}/etc
          postMountArgs+=(
            --symlink /etc/ld.so.conf ${pkgs.glibc}/etc/ld.so.conf
            --symlink /etc/ld.so.cache ${pkgs.glibc}/etc/ld.so.cache
          )
          add_layer /${libDir} ${pkgs.glibc.out}/lib
          add_layer /${libDir} ${runtimeLibraries}/lib
          add_layer /${libDir} ${usrEnv}/lib
          containerInitArgs=(${pkgs.glibc.bin}/bin/ldconfig /${libDir})
        else
          # On non-NixOS systems where /${libDir} is distinct from /usr/lib
          # (e.g. /usr/lib64 on Fedora/RHEL), expose unhermetic libraries in
          # both places so the host dynamic linker's default fallback path can
          # find them, in case they're not present in ld.so.cache.
          if [[ "$(canonical_dest /${libDir})" != /usr/lib ]]; then
            add_layer /${libDir} ${usrEnv}/lib
          fi
          export LD_LIBRARY_PATH="${runtimeLibraries}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        fi

        # --- Phase 2: Compile mount plan into bwrap arguments ---

        mapfile -t sortedDests < <(printf '%s\n' "''${!plannedDest[@]}" | sort)
        for dest in "''${sortedDests[@]}"; do
          extraLayers=()
          if [[ -n "''${layerMap[$dest]:-}" ]]; then
            mapfile -t extraLayers <<< "''${layerMap[$dest]}"
          fi
          isWritable="''${writableMap[$dest]:-0}"

          if [[ -n "''${rootBindMap[$dest]:-}" && ''${#extraLayers[@]} -eq 0 && "$isWritable" == 0 ]]; then
            case "''${rootBindMap[$dest]}" in
              dev-bind) mountArgs+=(--dev-bind "$dest" "$dest") ;;
              proc) mountArgs+=(--proc "$dest") ;;
              bind) mountArgs+=(--bind "$dest" "$dest") ;;
            esac
            continue
          fi

          layers=()
          hostPresent=0
          if [[ -d "$dest" ]]; then
            layers+=("$dest")
            hostPresent=1
          fi
          layers+=("''${extraLayers[@]}")

          if [[ -n "''${NIX_BUILD_TOP:-}" && "$hostPresent" == 1 ]]; then
            # Inside a Nix build sandbox, host directories like /bin and /etc
            # contain bind submounts (e.g. /bin/sh, /etc/resolv.conf) that make
            # bwrap's overlayfs mounts fail with EINVAL or obscure submounts.
            mountArgs+=(--tmpfs "$dest")
            merge_into_tmpfs "$dest" "''${layers[@]}"
          elif [[ "$isWritable" == 1 ]]; then
            for layer in "''${layers[@]}"; do
              mountArgs+=(--overlay-src "$layer")
            done
            mountArgs+=(--tmp-overlay "$dest")
          elif (( ''${#layers[@]} == 1 )); then
            mountArgs+=(--ro-bind "''${layers[0]}" "$dest")
          else
            for layer in "''${layers[@]}"; do
              mountArgs+=(--overlay-src "$layer")
            done
            mountArgs+=(--ro-overlay "$dest")
          fi
        done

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

        # Provide /var/tmp inside Nix build sandboxes where /var is absent;
        # standard Linux tools and Bazel configs (e.g.
        # `--sandbox_add_mount_pair=/var/tmp`) expect /var/tmp to exist.
        if [[ -n "''${NIX_BUILD_TOP:-}" && ! -e /var/tmp ]]; then
          postMountArgs+=(--tmpfs /var/tmp)
        fi

        # Finally, actually execute the sandbox.
        exec bwrap \
          "''${mountArgs[@]}" \
          "''${postMountArgs[@]}" \
          --setenv GENOVESE_BAZEL_ENV "$envId" \
          --die-with-parent \
          --chdir "$PWD" \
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
