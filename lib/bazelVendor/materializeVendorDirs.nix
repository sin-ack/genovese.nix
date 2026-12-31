# Materialize multiple vendor repositories into a vendor repository batch.
{
  lib,
  mkBazelDerivation,
}:
{
  # --- Dependencies ---
  startupArgs,
  commonArgs,
  pkgs,
  src,
  bazel,
  nativeBuildInputs,
  # --- Arguments ---
  repoHashes,
  canonicalNames,
  repositoryCache,
  vendorDir,
}:
let
  repoPartition = lib.partition (name: repoHashes ? ${name}) canonicalNames;
  # Repos that will be fetched via FOD, outside of the batch, to avoid bunching
  # separate downloads together (which would make the hash less stable and
  # force re-downloads).
  fodCanonicalNames = repoPartition.right;
  # Repos that will be materialized in a single batch.
  nonFodCanonicalNames = repoPartition.wrong;

  fodRepos = lib.genAttrs fodCanonicalNames materializeNetworkVendorDir;

  preHook = ''
    # When `bazel vendor` builds a vendor directory, it places a
    # `bazel-external` directory at the top of the vendor directory that points
    # to the external repositories that are not present in the vendor directory
    # (such as `_main`), which enables output base-independent handling of
    # operations like `rctx.symlink` (which would otherwise point into the
    # execroot). Such symlinks then become relative symlinks to the root of the
    # vendor dir.
    #
    # However, the symlink farm we construct for the vendor dir in
    # `mkBazelDerivation` makes this approach non-workable, because the relative
    # symlink is resolved relative to its real path, which is now part of the
    # Nix store instead of the build sandbox.
    #
    # Since `bazel vendor`-based materialization has a hard dependency on the
    # source tree at the moment anyway, we replace those symlinks with either:
    # - Hard copies, when in a FOD (since FODs cannot have references to other
    #   store paths).
    # - Symlinks into the source tree or vendor directory (depending on the
    #   target repository) otherwise.
    #
    # Usage: fixupBazelExternal [path to copied repo dir] [canonical name of repo] ["true" or "false", whether the repo is fetched via FOD]
    fixupBazelExternal() {
      local repoDir="$1"
      local canonicalName="$2"
      local useCopy="$3"
      shift 3

      while IFS= read -r -d "" link; do
        target="$(readlink "$link")"
        local linkUseCopy="$useCopy"
        local resolved=""
        if [[ "$target" =~ ^(\.\./)+bazel-external/([^/]+)/(.*)$ ]]; then
          targetRepo="''${BASH_REMATCH[2]}"
          targetSubpath="''${BASH_REMATCH[3]}"
          if [[ "$targetRepo" = "_main" ]]; then
            resolved="${src}/$targetSubpath"
          elif [[ -e "$BAZEL_VENDOR_DIR/$targetRepo/$targetSubpath" ]]; then
            resolved="$(readlink -f "$BAZEL_VENDOR_DIR/$targetRepo/$targetSubpath")"
          elif [[ -e "$BAZEL_VENDOR_DIR/bazel-external/$targetRepo/$targetSubpath" ]]; then
            resolved="$(readlink -f "$BAZEL_VENDOR_DIR/bazel-external/$targetRepo/$targetSubpath")"
            linkUseCopy=true
          fi
        elif [[ "$target" == ../* ]]; then
          local relLink="''${link#"$repoDir/"}"
          local virtualLinkDir
          virtualLinkDir="$(dirname "$BAZEL_VENDOR_DIR/$canonicalName/$relLink")"
          local virtualTarget
          virtualTarget="$(realpath -ms "$virtualLinkDir/$target")"
          if [[ "$virtualTarget" == "$BAZEL_VENDOR_DIR/"* ]]; then
            local relVendor="''${virtualTarget#"$BAZEL_VENDOR_DIR/"}"
            local targetRepo="''${relVendor%%/*}"
            if [[ "$targetRepo" != "$canonicalName" && "$targetRepo" != "bazel-external" && -e "$virtualTarget" ]]; then
              local candidate
              candidate="$(readlink -f "$virtualTarget")"
              # Only rewrite symlinks that resolve to an already-materialized
              # Nix store path; symlinks to sibling repos in the same batch
              # already resolve inside $out/repos/.
              if [[ "$candidate" == /nix/store/* ]]; then
                resolved="$candidate"
              fi
            fi
          fi
        fi
        if [[ -n "$resolved" && -e "$resolved" ]]; then
          chmod u+w "$(dirname "$link")"
          rm -f "$link"
          if $linkUseCopy; then
            cp -rL --no-preserve=mode "$resolved" "$link"
          else
            ln -s "$resolved" "$link"
          fi
        fi
      done < <(find "$repoDir" -type l -print0)
    }

    joinStrings() {
      local delimiter="''${1-}"
      local first="''${2-}"
      if shift 2; then
        printf %s "$first" "''${@/#/$delimiter}"
      fi
    }
  '';

  # Materialize a single FOD vendor repository.
  materializeNetworkVendorDir =
    canonicalName:
    mkBazelDerivation {
      name = "bzlmod-vendor-${lib.strings.sanitizeDerivationName canonicalName}";
      inherit
        pkgs
        src
        bazel
        nativeBuildInputs
        repositoryCache
        vendorDir
        ;

      outputHash = repoHashes.${canonicalName};
      outputHashMode = "nar";

      phases = [
        "buildPhase"
        "installPhase"
      ];

      inherit preHook;

      buildPhase = ''
        runHook preBuild

        cd "$src"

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
          echo "- This repository depends on a system tool:  Please add the tool to " >&2
          echo "  "'`nativeBuildInputs`'"." >&2
          echo "- This repository rule depends on other repositories (via e.g. rctx.read)," >&2
          echo "  in addition to depending on the network.  This is a currently known" >&2
          echo "  bug in genovese.nix and is being worked on." >&2
          echo "- The repository rule is broken:  Please ensure that "'`bazel build`'" works" >&2
          echo "  outside the Nix derivation." >&2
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
          fixupBazelExternal "$out" ${lib.escapeShellArg canonicalName} true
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
    };
in
{
  vendorRepos = fodRepos;
  batchedRepoNames = lib.genAttrs nonFodCanonicalNames (_: null);
  vendorRepoBatch = mkBazelDerivation {
    name = "bzlmod-vendor-batch-${toString (lib.length nonFodCanonicalNames)}repos";
    inherit
      pkgs
      src
      bazel
      nativeBuildInputs
      repositoryCache
      vendorDir
      ;

    phases = [
      "buildPhase"
      "installPhase"
    ];

    inherit preHook;

    buildPhase = ''
      runHook preBuild

      cd "$src"

      # --- BEGIN fodRepos ---
    ''
    + (lib.concatStringsSep "\n" (
      lib.mapAttrsToList (canonicalName: repo: ''
        if [[ ! -e "${repo}/.genovese-immaterial-repo" ]]; then
          ln -s "${repo}" "$BAZEL_VENDOR_DIR/${canonicalName}"
          echo 'pin("@@${canonicalName}")' >> "$BAZEL_VENDOR_DIR/VENDOR.bazel"
        fi

      '') fodRepos
    ))
    + ''
      # --- END fodRepos ---

      bisectRepos() {
        local start="$1"
        local end="$2"

        local count="$((end - start))"
        [[ "$count" -lt 1 ]] && {
          echo "Error: Invalid range supplied to bisectRepos" >&2
          exit 1
        }

        local -a repoArgs=()
        for ((i="$start"; i < "$end"; i++)); do
          repoArgs+=("--repo=@@''${repos[$i]}")
        done

        if ! bazel ${startupArgs} --noworkspace_rc vendor \
              ${commonArgs} \
              --experimental_repository_downloader_retries=0 \
              "''${repoArgs[@]}"; then
          if [[ "$count" -eq 1 ]]; then
            echo "''${repos[$start]}" >> "$out/failed-repos.txt"
          else
            local middle="$(((start + end + 1) / 2))"

            bisectRepos "$start" "$middle"
            bisectRepos "$middle" "$end"
          fi
        fi
      }

      mkdir -p "$out"
      touch "$out/failed-repos.txt"

      declare -a repos=(${lib.escapeShellArgs nonFodCanonicalNames})
      if [[ "''${#repos[@]}" -gt 0 ]]; then
        bisectRepos 0 "''${#repos[@]}"
      fi

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      declare -a repos=(${lib.escapeShellArgs nonFodCanonicalNames})
      mapfile -t failedRepos < "$out/failed-repos.txt"

      if [[ "''${#failedRepos[@]}" -gt 0 ]]; then
        echo >&2
        echo "---------------------------------------------------------------------" >&2
        echo "The following repositories failed to be materialized:" >&2
        echo >&2
        echo "    $(joinStrings ", " "''${failedRepos[@]}")" >&2
        echo >&2
        echo "This can be for one of many reasons:" >&2
        echo "- The repositories depend on a system tool:  Please add the tool to" >&2
        echo "  "'`nativeBuildInputs`'"." >&2
        echo "- The repository rule(s) depend on other repositories (via e.g. rctx.read)," >&2
        echo "  in addition to depending on the network.  This is a currently known" >&2
        echo "  bug in genovese.nix and is being worked on." >&2
        echo "- The repository rule is broken:  Please ensure that "'`bazel build`'" works" >&2
        echo "  outside the Nix derivation." >&2
        echo "- These repositories depend on the network to instantiate.  To resolve this," >&2
        echo "  please first add new, fake entries to "'`repoHashes`'" (or" >&2
        echo "  "'`perSystemRepoHashes."${pkgs.stdenv.buildPlatform.system}"`'" if platform-specific)" >&2
        echo "  to enable network access for these repositories:" >&2
        echo >&2
        echo "      genovese.lib.bazelVendor {" >&2
        echo "        # ..." >&2
        echo "        repoHashes = {" >&2
        for canonicalName in "''${failedRepos[@]}"; do
          echo "          \"$canonicalName\" = lib.fakeHash;" >&2
        done
        echo "        };" >&2
        echo "      }" >&2
        echo >&2
        echo "  Afterwards, re-run your Nix command, and replace "'`lib.fakeHash`'" with" >&2
        echo "  the expected hash Nix gives you for each repository (the 'got:' line)." >&2
        echo >&2
        echo "Please inspect the logs above to determine the best course of action." >&2
        exit 1
      else
        # The existence of this file indicates the batch failed, so get rid of
        # it if nothing failed.
        rm "$out/failed-repos.txt"

        mkdir -p "$out/repos"
        for canonicalName in "''${repos[@]}"; do
          if [[ -d "$BAZEL_VENDOR_DIR/$canonicalName" ]]; then
            cp -r --reflink=auto "$BAZEL_VENDOR_DIR/$canonicalName" "$out/repos/"
            # FIXME: Maybe do it as a second pass after the repo batch has settled?
            fixupBazelExternal "$out/repos/$canonicalName" "$canonicalName" false
          fi

          # Same as above: if the repo was not vendored, then it's immaterial.
          # In this case we don't have to mark anything since this derivation
          # represents N repos, vs. 0 or 1.
        done
      fi

      runHook postInstall
    '';
  };
}
