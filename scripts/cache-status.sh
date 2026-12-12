#!/usr/bin/env bash
# Read only. Check the exact paths of this checkout, including the default app.
set -euo pipefail
cd "$(dirname "$0")/.."
cache=https://cache.zekurio.me/zekurio
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for system in x86_64-linux aarch64-linux; do
  nix eval --json ".#packages.$system" --apply 'builtins.mapAttrs (_: p: p.outPath)' \
    | jq -r 'to_entries | group_by(.value)[] | [(map(.key) | join(",")), .[0].value] | @tsv' > "$tmp/paths"
  while IFS=$'\t' read -r names path; do
    key=${path#/nix/store/}
    status=$(curl -sS --retry 2 --max-time 20 -o "$tmp/info" -w '%{http_code}' "$cache/${key:0:32}.narinfo")
    case "$status" in
      200)
        grep -Fxq "StorePath: $path" "$tmp/info" || exit 1
        if grep -q '^Sig: zekurio:' "$tmp/info"; then result=signed; else result=unsigned; fi
        ;;
      404) result=missing ;;
      *) echo "$names: HTTP $status" >&2; exit 1 ;;
    esac
    printf '%s %-9s %-24s %s\n' "$system" "$result" "$names" "$path"
  done < "$tmp/paths"
done
