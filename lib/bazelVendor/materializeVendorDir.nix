{
  lib,
  mkBazelDerivation,
}:
{
  startupArgs,
  commonArgs,
  pkgs,
  src,
  bazel,
  nativeBuildInputs,
  repoHashes,
  canonicalName,
  repositoryCache,
  vendorDir,
}:
mkBazelDerivation (
  {
    name = "bzlmod-vendor-${canonicalName}";
    inherit
      pkgs
      src
      bazel
      nativeBuildInputs
      repositoryCache
      vendorDir
      ;

    phases = [
      "unpackPhase"
      "buildPhase"
      "installPhase"
    ];

    buildPhase = ''
      runHook preBuild

      if ! bazel ${startupArgs} --noworkspace_rc --batch \
            --host_jvm_args=-XX:ActiveProcessorCount=2 \
            vendor \
            ${commonArgs} \
            --jobs=2 \
            --loading_phase_threads=2 \
            --repo=@@${canonicalName} \
            --experimental_repository_downloader_retries=0; then
        echo >&2
        echo "---------------------------------------------------------------------" >&2
        echo '`bazel vendor`'" failed to run.  This can be for one of many reasons:" >&2
        echo >&2
        echo "- This repository depends on a system tool:  Please add the tool to " >&2
        echo "  "'`nativeBuildInputs`'"." >&2
        if ! ${lib.boolToString (repoHashes ? ${canonicalName})}; then
          echo "- This repository depends on the network to instantiate.  To resolve this," >&2
          echo "  please first add a new, fake entry to "'`repoHashes`'" (or" >&2
          echo "  "'`perSystemRepoHashes."${pkgs.stdenv.buildPlatform.system}"`'" if platform-specific)" >&2
          echo "  to enable network access for this derivation:" >&2
          echo >&2
          echo "      genovese.lib.bazelVendor {" >&2
          echo "        # ..." >&2
          echo "        repoHashes = {" >&2
          echo "          \"${canonicalName}\" = lib.fakeHash;" >&2
          echo "        };" >&2
          echo "      }" >&2
          echo >&2
          echo "  Afterwards, re-run your Nix command, and replace "'`lib.fakeHash`'" with" >&2
          echo "  the expected hash Nix gives you (the 'got:' line)." >&2
        fi
        echo >&2
        echo "Please inspect the logs above to determine the best course of action." >&2
        exit 1
      fi

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      if [[ -d "$BAZEL_VENDOR_DIR/${canonicalName}" ]]; then
        cp -r --reflink=auto "$BAZEL_VENDOR_DIR/${canonicalName}" "$out"

        # When `bazel vendor` builds a vendor directory, it places a
        # `bazel-external` directory at the top of the vendor directory
        # that points to the external repositories that are not present
        # in the vendor directory (such as `_main`), which enables
        # output base-independent handling of operations like
        # `rctx.symlink` (which would otherwise point into the execroot).
        # Such symlinks then become relative symlinks to the root of the
        # vendor dir.
        #
        # However, the symlink farm we construct for the vendor dir in
        # `mkBazelDerivation` makes this approach non-workable, because
        # the relative symlink is resolved relative to its real path,
        # which is now part of the Nix store instead of the build sandbox.
        #
        # Since `bazel vendor`-based materialization has a hard dependency
        # on the source tree at the moment anyway, we replace those
        # symlinks with either:
        # - Hard copies, when in a FOD (since FODs cannot have references
        #   to other store paths).
        # - Symlinks into the source tree or vendor directory (depending
        #   on the target repository) otherwise.
        while IFS= read -r -d "" link; do
          target="$(readlink "$link")"
          if [[ "$target" =~ ^(\.\./)+bazel-external/([^/]+)/(.*)$ ]]; then
            target_repo="''${BASH_REMATCH[2]}"
            target_subpath="''${BASH_REMATCH[3]}"
            resolved=""
            use_copy=${lib.boolToString (repoHashes ? ${canonicalName})}
            if [[ "$target_repo" = "_main" ]]; then
              resolved="${src}/$target_subpath"
            elif [[ -e "$BAZEL_VENDOR_DIR/$target_repo/$target_subpath" ]]; then
              resolved="$(readlink -f "$BAZEL_VENDOR_DIR/$target_repo/$target_subpath")"
            elif [[ -e "$BAZEL_VENDOR_DIR/bazel-external/$target_repo/$target_subpath" ]]; then
              resolved="$(readlink -f "$BAZEL_VENDOR_DIR/bazel-external/$target_repo/$target_subpath")"
              use_copy=true
            fi
            if [[ -n "$resolved" && -e "$resolved" ]]; then
              chmod u+w "$(dirname "$link")"
              rm -f "$link"
              if $use_copy; then
                cp -rL --no-preserve=mode "$resolved" "$link"
              else
                ln -s "$resolved" "$link"
              fi
            fi
          fi
        done < <(find "$out" -type l -print0)
      else
        # If `bazel vendor` succeeded yet there is no repo, it is likely
        # that this repository was called wih `local = True` or
        # `configure = True`, meaning it is intended to be regenerated at
        # build time locally and is never vendored by `bazel vendor`.
        # We call such repos "immaterial repos" and don't include them in
        # the final vendor directory.
        mkdir -p "$out"
        touch "$out/.genovese-immaterial-repo"
      fi

      runHook postInstall
    '';

    passthru = {
      inherit canonicalName;
    };
  }
  // (lib.optionalAttrs (repoHashes ? ${canonicalName}) {
    outputHash = repoHashes.${canonicalName};
    outputHashMode = "nar";
  })
)
