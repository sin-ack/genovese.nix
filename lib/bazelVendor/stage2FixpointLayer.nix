{
  lib,
  mkBazelDerivation,
  mkRepositoryCache,
  mkVendorDir,
  materializeManyRepos,
  materializationOf,
  bzlmodDeps,
}:
let
  parseRepoSpecsFile =
    {
      pkgs,
      src,
      materializers,
      file,
    }:
    let
      lines = lib.filter (l: l != "") (
        lib.splitString "\n" (builtins.unsafeDiscardStringContext (builtins.readFile file))
      );
    in
    lib.genAttrs' lines (
      line:
      let
        repository = builtins.fromJSON line;
      in
      lib.nameValuePair repository.canonicalName (materializationOf {
        inherit
          pkgs
          src
          materializers
          repository
          ;
      })
    );

  stage2FixpointLayer =
    {
      startupArgs,
      commonArgs,
      buildArgs,
      pkgs,
      src,
      bazel,
      nativeBuildInputs,
      targets,
      maxAttempts,
      repoHashes,
      unpackSourceDir,
      materializers,
      attempt,
      repositoryCacheFiles,
      vendorRepos,
      vendorRepoBatches,
      batchedRepoNames,
      discoveredRepoSpecs,
    }@args:
    if attempt > maxAttempts then
      throw ''
        bazelVendor stage 2 reached the maximum number of fixpoint attempts (${toString maxAttempts}).
        This usually means your build is failing analysis, but it also likely means that
        there's a bug.  Try increasing `maxAttempts`, or file a bug report (ideally with
        a minimal reproducer).
      ''
    else
      let
        currentRepositoryCache = mkRepositoryCache "bzlmod-stage2-repo-cache" repositoryCacheFiles;
        currentVendorDir = mkVendorDir {
          inherit pkgs;
          name = "bzlmod-stage2-vendor-dir";
          repos = vendorRepos;
          batches = vendorRepoBatches;
        };

        repoAlreadyMaterialized =
          canonicalName: !(vendorRepos ? ${canonicalName}) && !(batchedRepoNames ? ${canonicalName});

        buildAttempt = mkBazelDerivation {
          pname = "bzlmod-stage2-build-attempt";
          version = toString attempt;

          inherit
            pkgs
            src
            bazel
            nativeBuildInputs
            ;
          repositoryCache = currentRepositoryCache;
          vendorDir = currentVendorDir;

          # TODO: Maybe instead of unpacking, construct a symlink farm.
          phases = (lib.optional unpackSourceDir "unpackPhase") ++ [ "installPhase" ];

          installPhase = ''
            runHook preInstall

            ${lib.optionalString (!unpackSourceDir) ''cd "$src"''}

            mkdir -p "$out"
            if bazel ${startupArgs} build ${lib.concatStringsSep " " targets} \
              ${commonArgs} \
              ${buildArgs} \
              --nobuild \
              --keep_going \
              --experimental_repository_downloader_retries=0 \
              --build_event_json_file="$out/bep.json"; then
              touch "$out/SUCCESS"

              # To materialize the remaining meaningful repos (which were
              # materialized network-free), find only the repos that Bazel
              # would vendor itself (i.e., not immaterial repos), and instruct
              # the final vendor dir operation to just materialize those.
              #
              # Doing this at the individual repo level is much costlier than
              # doing it with a warm Bazel.

              shopt -s nullglob
              unvendored_repos=()
              unvendored_args=()
              for entry in "$(bazel ${startupArgs} info output_base)"/external/*; do
                repo_name="$(basename "$entry")"
                if ! [[ -d "$entry" ]] || [[ "$repo_name" = "bazel_tools" ]] || [[ "$repo_name" = "_main" ]]; then
                  continue
                fi

                if ! [[ -e "$BAZEL_VENDOR_DIR/$repo_name" ]]; then
                  unvendored_repos+=("$repo_name")
                  unvendored_args+=("--repo=@@$repo_name")
                fi
              done

              if (( ''${#unvendored_args[@]} > 0 )); then
                bazel ${startupArgs} vendor \
                  ${commonArgs} \
                  --experimental_repository_downloader_retries=0 \
                  "''${unvendored_args[@]}"
              fi

              touch "$out/external-repos.txt"
              for entry in "$BAZEL_VENDOR_DIR"/*; do
                repo_name="$(basename "$entry")"
                if ! [[ -d "$entry" ]] || [[ "$repo_name" = "bazel-external" ]] || [[ "$repo_name" = "_registries" ]]; then
                  continue
                fi
                echo "$repo_name" >> "$out/external-repos.txt"
              done
            fi

            # Collect repository specs from the warm Bazel server for just the
            # repositories touched by this attempt:
            # - Bazel 9+: dump Skyframe `REPO_DEFINITION` values filtered to
            #   touched repos (avoids Bazel's `dump --skyframe=value` NPE on
            #   errored nodes and never triggers unrelated/cascading module
            #   extensions).
            # - Bazel 8.4–8.9 (no `REPO_DEFINITION` SkyKeys): fall back to
            #   `bazel mod show_repo --output=streamed_jsonproto`.
            # - Bazel < 8.4: leaves `repo-specs.json` empty and falls back to
            #   `bazel vendor --repo=...`.
            # TODO: File upstream Bazel bug for the NullPointerException
            : > "$TMPDIR/repo-definitions.dump"
            : > "$out/repo-specs.json"
            if [[ -e "$out/SUCCESS" ]]; then
              bazel ${startupArgs} dump \
                ${commonArgs} \
                --experimental_ui_max_stdouterr_bytes=-1 \
                --skyframe=value \
                --skykey_filter='^REPO_DEFINITION:' \
                > "$TMPDIR/repo-definitions.dump" 2>/dev/null || true
              ${lib.getExe bzlmodDeps} repo-definitions "$TMPDIR/repo-definitions.dump" \
                > "$out/repo-specs.json" || true

              if ! [[ -s "$out/repo-specs.json" ]]; then
                new_vendored_args=()
                for repo_name in "''${unvendored_repos[@]}"; do
                  if [[ -d "$BAZEL_VENDOR_DIR/$repo_name" ]]; then
                    new_vendored_args+=("@@$repo_name")
                  fi
                done
                if (( ''${#new_vendored_args[@]} > 0 )); then
                  bazel ${startupArgs} mod show_repo \
                    ${commonArgs} \
                    --include_builtin \
                    --output=streamed_jsonproto \
                    --lockfile_mode=update \
                    --experimental_repository_downloader_retries=0 \
                    "''${new_vendored_args[@]}" \
                    >> "$out/repo-specs.json" 2>/dev/null || true
                fi
              fi
            else
              ${lib.getExe pkgs.jq} -r '
                .progress.stderr? // empty
                | scan("An error occurred during the fetch of repository \u0027([^\u0027]+)\u0027:")
                | .[0]
              ' "$out/bep.json" | sort -u > "$TMPDIR/fetched-repos.txt"

              ${lib.getExe pkgs.jq} -r '
                select(.aborted.reason? == "LOADING_FAILURE")
                | .id.unconfiguredLabel.label? // empty
                | select(startswith("//external:"))
                | ltrimstr("//external:")
              ' "$out/bep.json" | sort -u > "$TMPDIR/label-repos.txt"

              sort -u "$TMPDIR/fetched-repos.txt" "$TMPDIR/label-repos.txt" \
                > "$out/failed-repos.txt"

              fetched_pattern="$(
                sed 's/[][\.^$*+?(){}|\\]/\\&/g' "$TMPDIR/fetched-repos.txt" \
                  | paste -sd'|' - || true
              )"
              if [[ -n "$fetched_pattern" ]]; then
                bazel ${startupArgs} dump \
                  ${commonArgs} \
                  --experimental_ui_max_stdouterr_bytes=-1 \
                  --skyframe=value \
                  --skykey_filter="^REPO_DEFINITION:@@($fetched_pattern)$" \
                  >> "$TMPDIR/repo-definitions.dump" 2>/dev/null || true
              fi

              extra_pattern="$(
                comm -13 "$TMPDIR/fetched-repos.txt" "$TMPDIR/label-repos.txt" \
                  | sed 's/[][\.^$*+?(){}|\\]/\\&/g' \
                  | paste -sd'|' - || true
              )"
              if [[ -n "$extra_pattern" ]]; then
                bazel ${startupArgs} dump \
                  ${commonArgs} \
                  --experimental_ui_max_stdouterr_bytes=-1 \
                  --skyframe=value \
                  --skykey_filter="^REPO_DEFINITION:@@($extra_pattern)$" \
                  >> "$TMPDIR/repo-definitions.dump" 2>/dev/null || true
              fi

              ${lib.getExe bzlmodDeps} repo-definitions "$TMPDIR/repo-definitions.dump" \
                > "$out/repo-specs.json" || true

              if ! [[ -s "$out/repo-specs.json" ]]; then
                mapfile -t fetched_args < <(sed 's/^/@@/' "$TMPDIR/fetched-repos.txt")
                if (( ''${#fetched_args[@]} > 0 )); then
                  bazel ${startupArgs} mod show_repo \
                    ${commonArgs} \
                    --include_builtin \
                    --output=streamed_jsonproto \
                    --lockfile_mode=update \
                    --experimental_repository_downloader_retries=0 \
                    "''${fetched_args[@]}" \
                    >> "$out/repo-specs.json" 2>/dev/null || true
                fi

                mapfile -t extra_args < <(comm -13 "$TMPDIR/fetched-repos.txt" "$TMPDIR/label-repos.txt" | sed 's/^/@@/')
                if (( ''${#extra_args[@]} > 0 )); then
                  bazel ${startupArgs} mod show_repo \
                    ${commonArgs} \
                    --include_builtin \
                    --output=streamed_jsonproto \
                    --lockfile_mode=update \
                    --experimental_repository_downloader_retries=0 \
                    "''${extra_args[@]}" \
                    >> "$out/repo-specs.json" 2>/dev/null || true
                fi
              fi
            fi

            runHook postInstall
          '';
        };

        attemptRepoSpecs = parseRepoSpecsFile {
          inherit pkgs src materializers;
          file = "${buildAttempt}/repo-specs.json";
        };
        nextDiscoveredRepoSpecs = discoveredRepoSpecs // attemptRepoSpecs;
      in
      if builtins.pathExists "${buildAttempt}/SUCCESS" then
        # Amazing, we actually created a full Bazel vendor directory!
        # Pick up any repos that were materialized during the last batch and
        # construct the final vendorDir.
        let
          allMaterializedRepos = lib.filter (l: l != "") (
            lib.splitString "\n" (
              builtins.unsafeDiscardStringContext (builtins.readFile "${buildAttempt}/external-repos.txt")
            )
          );
          missingMaterializedRepos = lib.filter repoAlreadyMaterialized allMaterializedRepos;

          finalBatch = materializeManyRepos {
            inherit
              startupArgs
              commonArgs
              pkgs
              src
              bazel
              nativeBuildInputs
              repoHashes
              ;

            canonicalNames = missingMaterializedRepos;
            baseRepositoryCacheFiles = repositoryCacheFiles;
            baseVendorRepos = vendorRepos;
            baseVendorRepoBatches = vendorRepoBatches;
            baseBatchedRepoNames = batchedRepoNames;
            discoveredRepoSpecs = nextDiscoveredRepoSpecs;
          };
        in
        (mkVendorDir {
          inherit pkgs;
          name = "genovese-bazel-vendor";
          repos = finalBatch.vendorRepos;
          batches = finalBatch.vendorRepoBatches;
        }).overrideAttrs
          {
            passthru.repositoryCache = finalBatch.repositoryCache;
          }
      else
        let
          failedRepoNames = lib.filter (l: l != "") (
            lib.splitString "\n" (
              builtins.unsafeDiscardStringContext (builtins.readFile "${buildAttempt}/failed-repos.txt")
            )
          );

          reposToMaterialize = lib.filter repoAlreadyMaterialized failedRepoNames;
        in
        if failedRepoNames == [ ] then
          throw ''
            Bazel build failed without revealing any new repositories to materialize.

            Usually this means that there is an error in the build definition itself,
            outside of genovese.nix.  If Bazel works normally outside of Nix, however,
            please file a bug report, ideally with a minimal reproducer.  Thanks, and
            sorry for the trouble!

            You can see the relevant logs by running:

                nix log ${buildAttempt.drvPath}
          ''
        else if reposToMaterialize == [ ] then
          throw ''
            Bazel build failed on repositories that were already materialized:

                @@${lib.join ", @@" failedRepoNames}

            You can see the relevant logs by running:

                nix log ${buildAttempt.drvPath}
          ''
        else
          let
            materializationResult = materializeManyRepos {
              inherit
                startupArgs
                commonArgs
                pkgs
                src
                bazel
                nativeBuildInputs
                repoHashes
                ;

              canonicalNames = reposToMaterialize;
              baseRepositoryCacheFiles = repositoryCacheFiles;
              baseVendorRepos = vendorRepos;
              baseVendorRepoBatches = vendorRepoBatches;
              baseBatchedRepoNames = batchedRepoNames;
              discoveredRepoSpecs = nextDiscoveredRepoSpecs;
            };
          in
          stage2FixpointLayer (
            args
            // {
              attempt = attempt + 1;
              inherit (materializationResult)
                repositoryCacheFiles
                vendorRepos
                vendorRepoBatches
                batchedRepoNames
                ;
              discoveredRepoSpecs = nextDiscoveredRepoSpecs;
            }
          );
in
stage2FixpointLayer
