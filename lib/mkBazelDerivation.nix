# Create a derivation that provides, as part of its nativeBuildInputs, a Bazel
# executable for the build platform.
#
# Most users should not use this derivation builder directly, and prefer
# `bazelBuild`/`bazelTest`/`bazelRun` instead.
{
  mkBazels,
  enableInstallBaseShim,
  enableAppCds,
}:
{
  # The Nixpkgs package set to use for the derivation.
  pkgs,
  # The Bazel derivation to use for this build.  If not provided, the default
  # Bazel derivation the library is instantiated with will be used.
  bazel ? null,
  # The vendor directory to use.  This argument is practically mandatory for all
  # Bzlmod-based builds.  To obtain it, please see the documentation of
  # `genovese.bazelVendor`.
  #
  # If provided, all Bazel commands will pick up --vendor_dir.
  vendorDir ? null,
  # Internal use only.  Specifies a `repositoryCache` to use when
  # `vendorDir.repositoryCache` is null.
  repositoryCache ? null,
  ...
}@args:
let
  inherit (pkgs) lib;
  buildSystem = pkgs.stdenv.buildPlatform.system;

  rest = lib.removeAttrs args [
    "pkgs"
    "bazel"
    "vendorDir"
    "repositoryCache"
  ];
  bazelToUse = if bazel != null then bazel else mkBazels.${buildSystem} pkgs;

  isDarwin = pkgs.stdenv.buildPlatform.isDarwin;

  # Bazel performs two checks on the install base:
  # - That it can write a lockfile next to the install base directory.
  # - That file dates are in the far future.
  #
  # While the former is easy to fix, the latter would require a full copy which
  # is very expensive on disk I/O.  To avoid to copy altogether, we pass a small
  # LD_PRELOAD/DYLD_INSERT_LIBRARIES library that intercepts stat() calls for
  # our install base only and returns a date in the future, removing itself once
  # it reaches down to the Bazel client binary.
  installBaseShim =
    pkgs.runCommandCC ("genovese-install-base-shim" + (if isDarwin then ".dylib" else ".so")) { }
      (
        if isDarwin then
          ''
            $CC -dynamiclib -fPIC -Os -Wall -Wextra -Werror -o $out ${./install-base-shim.c}
          ''
        else
          ''
            $CC -shared -fPIC -Os -Wall -Wextra -Werror -o $out ${./install-base-shim.c} -ldl
          ''
      );

  bazelWrapped = pkgs.writeShellApplication {
    name = "bazel";
    derivationArgs = lib.optionalAttrs (bazelToUse ? version) {
      inherit (bazelToUse) version;
    };
    text =
      if isDarwin then
        ''
          export GENOVESE_INSTALL_BASE="''${GENOVESE_INSTALL_BASE:-''${HOME:-}/install}"
          export DYLD_INSERT_LIBRARIES="${installBaseShim}''${DYLD_INSERT_LIBRARIES:+:$DYLD_INSERT_LIBRARIES}"
          exec ${lib.getExe bazelToUse} "$@"
        ''
      else
        ''
          export GENOVESE_INSTALL_BASE="''${GENOVESE_INSTALL_BASE:-''${HOME:-}/install}"
          export LD_PRELOAD="${installBaseShim}''${LD_PRELOAD:+:$LD_PRELOAD}"
          exec ${lib.getExe bazelToUse} "$@"
        '';
  };

  # A significant chunk of Bazel's cold startup time is extracting the install
  # base and loading/linking JVM classes, which hurts especially with small
  # derivations like Vendor Mode repo materialization.  To avoid that, we
  # extract the install base and pre-build a JVM AOT/CDS cache in a warmup
  # derivation, splitting them into separate outputs (`installBase` and `cds`)
  # so that `cds` is only pulled into closures when `enableAppCds` is enabled.
  warmup = pkgs.stdenvNoCC.mkDerivation (
    lib.optionalAttrs (bazelToUse ? version) { inherit (bazelToUse) version; }
    // {
      name = bazelToUse.name + "-warmup";
      outputs = [
        "out"
        "cds"
      ];

      nativeBuildInputs = [
        bazelToUse
        pkgs.findutils
      ];

      phases = [ "installPhase" ];
      installPhase = ''
        runHook preInstall

        export HOME="''${TMPDIR:-/tmp}/bazel-home"
        mkdir -p "$HOME" "$cds"

        # Run some dummy command to make Bazel extract its install base.
        # Extract into $TMPDIR first because Bazel creates `<install_base>.lock`
        # next to the install base (which would be outside "$installBase") and
        # that makes the nix-darwin sandbox very upset.
        ${lib.getExe bazelToUse} --output_user_root="$TMPDIR/root" --install_base="$TMPDIR/install-base" --batch help >/dev/null

        # Under Darwin with sandbox = true, Seatbelt blocks both /usr/bin/env
        # and /bin/bash, and we have no mount namespaces to work around this
        # with.  This technically modifies the install base, but hopefully in
        # an innocuous manner.
        patchShebangs "$TMPDIR/install-base"

        # Normalize install-base mtimes to match what the JVM will observe at
        # runtime in downstream derivations (JVM AOT/CDS checks A-server.jar's
        # mtime and rejects the archive on mismatch):
        # - With `enableInstallBaseShim`, Nix resets store mtimes to epoch 1
        #   and the shim strips itself before spawning the JVM, so the JVM sees
        #   1970-01-01 00:00:01 UTC.
        # - Without `enableInstallBaseShim`, downstream derivations copy the
        #   install base and touch all files to 2099-12-31 23:59:59 UTC.
        TZ=UTC find "$TMPDIR/install-base" -exec touch -t ${
          if enableInstallBaseShim then "197001010000.01" else "209912312359.59"
        } \{\} \+

        # Build a Project Leyden AOT cache when the embedded JDK supports it
        # (JDK 25+, JEP 514).
        jdk_release="$TMPDIR/install-base/embedded_tools/jdk/release"
        jdk_major=""
        if [[ -r "$jdk_release" ]]; then
          jdk_version="$(sed -n 's/^JAVA_VERSION="\([0-9]*\).*/\1/p' "$jdk_release")"
          jdk_major="$jdk_version"
        fi

        if [[ -n "$jdk_major" ]] && (( jdk_major >= 25 )); then
          mkdir -p "$TMPDIR/warmup-ws"
          cat > "$TMPDIR/warmup-ws/MODULE.bazel" <<'EOF'
        module(name = "warmup")
        EOF
          cat > "$TMPDIR/warmup-ws/BUILD.bazel" <<'EOF'
        filegroup(name = "empty", srcs = [])
        EOF

          # Running an offline `build --nobuild` exercises Bazel's server
          # bootstrap, Starlark, Skyframe, and Bzlmod loading paths.  (It does
          # blow up because it can't reach the network but that doesn't matter
          # for our purposes.)
          (
            cd "$TMPDIR/warmup-ws"
            ${
              if enableInstallBaseShim then
                ''GENOVESE_INSTALL_BASE="$TMPDIR/install-base" ${lib.getExe bazelWrapped}''
              else
                lib.getExe bazelToUse
            } \
              --output_user_root="$TMPDIR/root-aot" \
              --install_base="$TMPDIR/install-base" \
              --batch \
              --host_jvm_args="-XX:AOTCacheOutput=$cds/bazel.aot" \
              build --nobuild --registry=file:///nonexistent --lockfile_mode=off //:empty \
              >/dev/null 2>&1 || true
          )

          if [[ ! -s "$cds/bazel.aot" ]]; then
            ${
              if enableInstallBaseShim then
                ''GENOVESE_INSTALL_BASE="$TMPDIR/install-base" ${lib.getExe bazelWrapped}''
              else
                lib.getExe bazelToUse
            } \
              --output_user_root="$TMPDIR/root-aot-help" \
              --install_base="$TMPDIR/install-base" \
              --batch \
              --host_jvm_args="-XX:AOTCacheOutput=$cds/bazel.aot" \
              help >/dev/null
          fi
        fi

        mv "$TMPDIR/install-base" "$out"

        runHook postInstall
      '';
    }
  );
in
if (baseNameOf (lib.getExe bazelToUse)) != "bazel" then
  throw ''
    The provided Bazel derivation does not expose the main Bazel executable as
    "bazel".  This will break the default usage of Bazel in all cases.  Please
    ensure that your Bazel derivation sets meta.mainProgram = "bazel" and also
    exposes the "bazel" executable.
  ''
else
  pkgs.stdenvNoCC.mkDerivation (
    rest
    // {
      nativeBuildInputs = [
        pkgs.cacert
      ]
      ++ (rest.nativeBuildInputs or [ ])
      ++ lib.optionals (!enableInstallBaseShim) [
        pkgs.findutils
      ];

      __darwinAllowLocalNetworking = true;

      # Bazel writes its output_user_root under $HOME/.cache/bazel by default,
      # which fails because Nix will set HOME to /homeless-shelter to catch
      # bad-behaving programs.
      preHook =
        let
          repoCache = vendorDir.repositoryCache or repositoryCache;
          bazelBase = if enableInstallBaseShim then bazelWrapped else bazelToUse;
        in
        (rest.preHook or "")
        + ''
          export HOME="''${TMPDIR:-/tmp}/bazel-home"
          mkdir -p "$HOME" "$HOME/bin"

          ${
            if enableInstallBaseShim then
              ''ln -sfn "${warmup.out}" "$HOME/install"''
            else
              ''
                # Unfortunately Bazel throws us a curveball here, in that the
                # install base is expected to have a timestamp in the future
                # (now + 10 years).  This conflicts with Nix's override of the
                # timestamps to "1" (1970-01-01).  Therefore, to avoid full copies,
                # we must use cp --reflink and touch the install base into the
                # far future.
                cp -r --reflink=auto "${warmup.out}" "$HOME/install"
                TZ=UTC find "$HOME/install" -exec touch -t 209912312359.59 \{\} \+
              ''
          }

          cat > "$HOME/genovese.bazelrc" <<EOF
          # Actually make Bazel use the warmed up install base by pointing to
          # it.  We pass this file via --bazelrc from our $HOME/bin/bazel
          # wrapper so it works even if the user passes --nohome_rc.
          startup --install_base=$HOME/install
          # Disable Bazel's per-action network namespace ('linux-sandbox -N')
          # because Nix's build sandbox already isolates networking and omits
          # '/sys', causing 'mount("sysfs", "/sys", ...)' inside 'linux-sandbox'
          # to fail with EPERM for workspaces that set
          # '--nosandbox_default_allow_network' (e.g. 'bazelrc-preset.bzl').
          common --sandbox_default_allow_network
          ${lib.optionalString pkgs.stdenv.buildPlatform.isDarwin ''
            # On Darwin, Nix's build sandbox already runs inside 'sandbox-exec'
            # and macOS forbids nested 'sandbox-exec' ('sandbox_apply: Operation
            # not permitted'), so disable Bazel's 'darwin-sandbox'.
            build --spawn_strategy=local
            # JVM's own user.home does not seem to respect the HOME environment
            # variable on Darwin, so force it to do so.
            startup --host_jvm_args=-Duser.home=$HOME
          ''}

          # Make Bazel's build output more compatible with 'nix build' and
          # '--print-build-logs' output (since Nix logs are append-only rather
          # than emulating a terminal).
          common --show_progress_rate_limit=10
          common --curses=no
          common --color=yes
          EOF
          ${lib.optionalString enableAppCds ''
            if [[ -f "${warmup.cds}/bazel.aot" ]]; then
              cat >> "$HOME/genovese.bazelrc" <<EOF
            startup --host_jvm_args=-XX:AOTCache=${warmup.cds}/bazel.aot
            startup --host_jvm_args=-Xlog:aot=off,cds=off
            EOF
            fi
          ''}
        ''
        + (lib.optionalString (vendorDir != null) ''
          export BAZEL_VENDOR_DIR="$HOME/vendor"

          mkdir -p "$BAZEL_VENDOR_DIR"
          ln -s "${vendorDir}"/* "$BAZEL_VENDOR_DIR"
          rm -f "$BAZEL_VENDOR_DIR/VENDOR.bazel"
          cp --no-preserve=mode "${vendorDir}/VENDOR.bazel" "$BAZEL_VENDOR_DIR/"

          cat >> "$HOME/genovese.bazelrc" <<EOF
          common --vendor_dir=$BAZEL_VENDOR_DIR
          EOF
        '')
        + (lib.optionalString (repoCache != null) ''
          # Bazel may write new entries into --repository_cache even in offline
          # builds (e.g. when fetching from a `file://` registry in the
          # workspace, or during a FOD with network access).  Since `repoCache`
          # is a read-only Nix store path, construct a writable symlink farm.
          export BAZEL_REPO_CACHE="$HOME/repo-cache"
          cp -rs "${repoCache}" "$BAZEL_REPO_CACHE"
          chmod -R u+w "$BAZEL_REPO_CACHE"

          cat >> "$HOME/genovese.bazelrc" <<EOF
          common --repository_cache=$BAZEL_REPO_CACHE
          ${lib.optionalString (lib.versionAtLeast bazelToUse.version "8.3.0") "common --repo_contents_cache="}
          # FIXME: Support mirrors and downloader config (currently breaks
          #        canonical ID in cache)
          ${lib.optionalString (lib.versionAtLeast bazelToUse.version "8.4.0") "common --module_mirrors="}
          common --downloader_config=
          EOF
        '')
        + ''
          cat > "$HOME/bin/bazel" <<EOF
          #!${pkgs.runtimeShell}
          if (( \$# == 1 )) && [[ "\$1" == "--version" || "\$1" == "--help" || "\$1" == "-h" ]]; then
            exec ${lib.getExe bazelBase} "\$@"
          fi
          exec ${lib.getExe bazelBase} --bazelrc="$HOME/genovese.bazelrc" "\$@"
          EOF
          chmod +x "$HOME/bin/bazel"
        '';

      # Prepend $HOME/bin in postHook (which runs after nativeBuildInputs are
      # added to PATH) so our derivation-specific bazel wrapper always wins.
      postHook = (rest.postHook or "") + ''
        export PATH="$HOME/bin:$PATH"
      '';
    }
  )
