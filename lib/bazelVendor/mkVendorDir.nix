{ lib }:
{
  pkgs,
  name,
  repos,
}:
pkgs.runCommand name { } (
  ''
    mkdir -p "$out"
    touch "$out/VENDOR.bazel"
  ''
  + lib.concatStringsSep "\n" (
    lib.mapAttrsToList (canonicalName: repo: ''
      if [[ ! -e "${repo}/.genovese-immaterial-repo" ]]; then
        ln -s "${repo}" "$out/${canonicalName}"
        echo 'pin("@@${canonicalName}")' >> "$out/VENDOR.bazel"
      fi
    '') repos
  )
)
