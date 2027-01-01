#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
site="$(realpath -m "${1:-$repo_root/_site}")"

worktrees=()
cleanup() {
  for worktree in "${worktrees[@]}"; do
    git -C "$repo_root" worktree remove --force "$worktree" 2>/dev/null || true
  done
}
trap cleanup EXIT

build_docs() {
  local dir="$1"
  local dest="$2"
  local out

  out="$(cd "$dir" && nix build --no-link --print-out-paths .#docs)"
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -R "$out"/. "$dest/"
  chmod -R u+w "$dest"
}

mkdir -p "$site"
build_docs "$repo_root" "$site/master"

versions=()
while IFS= read -r tag; do
  if ! git -C "$repo_root" cat-file -e "$tag:ndg.toml" 2>/dev/null; then
    continue
  fi

  versions+=("$tag")
  worktree="$(mktemp -d)"
  rmdir "$worktree"
  git -C "$repo_root" worktree add --detach "$worktree" "$tag" >/dev/null
  worktrees+=("$worktree")
  build_docs "$worktree" "$site/$tag"
done < <(git -C "$repo_root" tag --list 'v*' --sort=-v:refname)

{
  cat <<'HTML'
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>genovese.nix documentation</title>
    <style>
      :root { color-scheme: light dark; font-family: system-ui, sans-serif; }
      body { margin: 0; display: grid; min-height: 100vh; place-items: center; }
      main { max-width: 42rem; padding: 2rem; }
      h1 { margin-bottom: 0.25rem; }
      ul { line-height: 1.8; padding-left: 1.25rem; }
      a { color: inherit; }
    </style>
  </head>
  <body>
    <main>
      <h1>genovese.nix</h1>
      <p>Fresh, unadulterated Bazel right in your Nix!</p>
      <h2>Documentation</h2>
      <ul>
        <li><a href="master/">master (development)</a></li>
HTML
  for version in "${versions[@]}"; do
    printf '        <li><a href="%s/">%s</a></li>\n' "$version" "$version"
  done
  cat <<'HTML'
      </ul>
    </main>
  </body>
</html>
HTML
} > "$site/index.html"
