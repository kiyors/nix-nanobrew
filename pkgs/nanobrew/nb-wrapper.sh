#!/bin/sh
# nanobrew is installed read-only from the Nix store, so its self-update
# commands would try to overwrite a store path. Updates come from bumping
# the nix-nanobrew flake input instead.
case "${1:-}" in
  update | self-update | autoupdate | auto-update)
    echo "nb: this nanobrew (@version@) is managed by Nix and cannot update itself." >&2
    echo "nb: update the nix-nanobrew flake input and rebuild instead." >&2
    echo "nb: to refresh only the package registry, run: nb update-registry" >&2
    exit 1
    ;;
esac
exec "@out@/libexec/nanobrew/nb" "$@"
