#!/bin/sh
# Block self-update verbs; nb lives in the read-only Nix store.
for _a in "$@"; do
  case "$_a" in
    -*) continue ;;
    update | self-update | autoupdate | auto-update)
      echo "nb: nanobrew (@version@) is managed by Nix; update the flake input instead." >&2
      echo "nb: to refresh only the package registry, run: nb update-registry" >&2
      exit 1
      ;;
    *) break ;;
  esac
done
exec "@out@/libexec/nanobrew/nb" "$@"
