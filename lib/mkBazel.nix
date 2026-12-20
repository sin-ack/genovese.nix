{
  mkBazelEnv,
  mkBazelRuntimeLibraries,
}:
{
  # Nixpkgs instantiated for the local system.  This should be compatible with
  # the platform of the Bazel binary being downloaded.
  pkgs,
  # The URL of the Bazel release to download.  This should point directly to the
  # standalone Bazel binary for the current system.
  url,
  # The integrity hash of the Bazel release.
  hash,
  # The version of Bazel being downloaded.  Based on the version given, some
  # tweaks may be applied to the resulting derivation to increase compatibility
  # and hermeticity.
  version,
}:
let
  src = pkgs.fetchurl {
    inherit url hash;
  };

  # Darwin doesn't really need a sandbox because Bazel links against foundation
  # libraries and zlib, both of which are present on a base macOS installation.
  #
  # OTOH, with Linux all bets are off so we need to provide some sort of
  # sandboxing mechanism.
  buildNeedsSandbox = pkgs.stdenv.buildPlatform.isLinux;

  bazelUnwrapped = pkgs.stdenvNoCC.mkDerivation {
    pname = "bazel-unwrapped";
    inherit version src;

    meta = {
      description = "Bazel build system";
      homepage = "https://bazel.build";
      platforms = [ pkgs.stdenvNoCC.buildPlatform.system ];
      license = pkgs.lib.licenses.asl20;
      mainProgram = "bazel";
    };

    phases = [ "installPhase" ];
    installPhase =
      # bash
      ''
        install -Dm755 $src $out/bin/bazel
      '';
  };
in
if buildNeedsSandbox then
  let
    inherit (pkgs) lib;

    bazelEnv = mkBazelEnv {
      inherit pkgs version;
    };

    runtimeLibraries = mkBazelRuntimeLibraries { inherit pkgs; };
  in
  pkgs.writeShellApplication {
    name = "bazel";
    derivationArgs = {
      inherit version;
    };
    meta = {
      description = "Bazel ${version} with a hermetic runtime environment";
    };

    runtimeInputs = [
      bazelEnv
      runtimeLibraries
    ];
    text =
      # bash
      ''
        # If we're not running under either NixOS or a Nix build sandbox,
        # avoid sandboxing entirely and just supply the runtime libraries
        # through LD_LIBRARY_PATH.
        if [[ ! -e /etc/NIXOS && -z "''${NIX_BUILD_TOP:-}" ]]; then
          export LD_LIBRARY_PATH="${runtimeLibraries}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
          exec ${pkgs.lib.getExe bazelUnwrapped} "$@"
        fi

        # The user might end up running the wrapped Bazel while they're within
        # the sandboxed env already, in which case don't nest the sandbox
        # (as it caused some weird issues beforehand).
        #
        # Note that we can't rely on the environment variable since it may be
        # unset in some way, but the sandbox will always have a system bazelrc
        # that sets the startup flag for sandbox busting.  We nest the sandbox
        # anyway if the sandboxes differ as Bazel will restart then anyhow.
        marker='startup --host_jvm_args=-Dgenovese.bazel_env=${lib.getExe bazelEnv}'
        if [[ -r /etc/bazel.bazelrc &&
              $'\n'"$(</etc/bazel.bazelrc)"$'\n' == *$'\n'"$marker"$'\n'* ]]; then
          exec ${lib.getExe bazelUnwrapped} "$@"
        fi

        # Ok, no sandbox, so we must go into it.
        exec ${pkgs.lib.getExe bazelEnv} ${lib.getExe bazelUnwrapped} "$@"
      '';
  }
else
  bazelUnwrapped
