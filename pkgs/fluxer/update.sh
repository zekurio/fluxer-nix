#!/usr/bin/env nix-shell
#!nix-shell -i bash -p curl jq nix
# shellcheck shell=bash
# Pins the newest Fluxer server release in release.json.
#
# Upstream publishes every release as fluxer-release@<version>, built from one
# commit on main. Dependency hashes (Cargo vendor directories, pnpm stores,
# Gleam Hex packages, spellcheck dictionaries) are refetched when the commit
# changes. To do that, the script blanks each hash, builds the fetcher and
# reads the hash Nix reports.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
release_file=${1:-$root/pkgs/fluxer/release.json}
repo=fluxerapp/fluxer

# GitHub allows few unauthenticated API requests per address, and CI runners
# share addresses.
auth=()
if [[ -n ${GITHUB_TOKEN:-} ]]; then
  auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

# Fixed-output dependencies, as "<hash key> <flake attribute>".
deps=(
  "cargoDeps fluxer-admin.cargoDeps"
  "apiPnpmDeps fluxer-api.pnpmDeps"
  "webPnpmDeps fluxer-web.pnpmDeps"
  "gatewayGleamDeps fluxer-gateway.gleamDeps"
  "gatewayNifCargoDeps fluxer-gateway.nifCargoDeps"
  "spellcheckDictionaries fluxer-static.spellcheckDictionaries"
)

tag=$(
  curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/releases?per_page=100" \
    | jq -r '[.[] | select((.tag_name | startswith("fluxer-release@")) and (.draft | not) and (.prerelease | not))]
      | if length == 0 then error("no fluxer-release in the last 100 releases") else max_by(.published_at).tag_name end'
)
version=${tag#fluxer-release@}
rev=$(
  curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/commits/fluxer-release%40$version" \
    | jq -r '.sha // error("could not resolve commit for '"$tag"'")'
)

old=$(cat "$release_file" 2>/dev/null || echo '{}')
old_version=$(jq -r '.version // "none"' <<<"$old")
old_rev=$(jq -r '.rev // ""' <<<"$old")

if [ "$old_rev" = "$rev" ]; then
  hashes=$(jq '.hashes // {}' <<<"$old")
else
  hashes='{}'
fi

if [ -z "$(jq -r '.src // empty' <<<"$hashes")" ]; then
  src_hash=$(nix flake prefetch --json "github:$repo/$rev" | jq -r .hash)
  hashes=$(jq --arg h "$src_hash" '.src = $h' <<<"$hashes")
fi

jq -n --arg version "$version" --arg rev "$rev" --argjson hashes "$hashes" \
  '{version: $version, rev: $rev, hashes: $hashes}' >"$release_file"

for dep in "${deps[@]}"; do
  read -r key attr <<<"$dep"
  if jq -e --arg k "$key" '(.hashes[$k] // "") != ""' "$release_file" >/dev/null; then
    continue
  fi
  # An empty hash makes Nix fetch and print the real one.
  jq --arg k "$key" '.hashes[$k] = ""' "$release_file" >"$release_file.tmp"
  mv "$release_file.tmp" "$release_file"
  out=$(nix build --no-link "$root#$attr" 2>&1 || true)
  hash=$(sed -nE 's/^ *got: *(sha256-[^ ]+)$/\1/p' <<<"$out" | tail -n1)
  if [ -z "$hash" ]; then
    printf '%s\n' "$out" >&2
    echo "could not determine the hash of $attr" >&2
    exit 1
  fi
  jq --arg k "$key" --arg h "$hash" '.hashes[$k] = $h' "$release_file" >"$release_file.tmp"
  mv "$release_file.tmp" "$release_file"
done

if [ "$old_version" = "$version" ]; then
  echo "fluxer: already at $version"
else
  echo "fluxer: $old_version -> $version"
fi
