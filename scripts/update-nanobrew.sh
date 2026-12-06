#!/usr/bin/env bash
# Update pkgs/nanobrew/sources.json to a nanobrew release.
#
# Usage: scripts/update-nanobrew.sh [version]   (default: latest release)
#
# Pins, for one release tag:
#   - the prebuilt `nb` tarball for every supported platform (hash taken
#     from the `.sha256` file published next to each asset)
#   - the source tarball (for `nanobrew-from-source`)
#   - the Zig version upstream CI used for that tag
#
# Requires: curl, jq, nix. Set GITHUB_TOKEN to avoid API rate limits.
set -euo pipefail

REPO="justrach/nanobrew"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCES="$SCRIPT_DIR/../pkgs/nanobrew/sources.json"

for cmd in curl jq nix; do
  command -v "$cmd" >/dev/null || { echo "error: $cmd is required" >&2; exit 1; }
done

curl_gh() {
  local auth=()
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  fi
  curl -fsSL --retry 3 "${auth[@]}" "$@"
}

to_sri() {
  nix --extra-experimental-features nix-command hash convert --hash-algo sha256 --to sri "$1"
}

if [[ $# -ge 1 ]]; then
  TAG="v${1#v}"
  RELEASE_URL="https://api.github.com/repos/$REPO/releases/tags/$TAG"
else
  RELEASE_URL="https://api.github.com/repos/$REPO/releases/latest"
fi

RELEASE="$(curl_gh "$RELEASE_URL")"
TAG="$(jq -r .tag_name <<<"$RELEASE")"
VERSION="${TAG#v}"
CURRENT="$(jq -r .version "$SOURCES" 2>/dev/null || echo none)"

echo "current: $CURRENT, target: $VERSION"
if [[ "$CURRENT" == "$VERSION" && "${FORCE:-0}" != "1" ]]; then
  echo "Already up to date (set FORCE=1 to re-pin)."
  exit 0
fi

# Nix system -> release asset name. Intel Macs are not supported (nixpkgs
# dropped x86_64-darwin after 26.05).
declare -A ASSETS=(
  [aarch64-darwin]="nb-arm64-apple-darwin.tar.gz"
  [aarch64-linux]="nb-aarch64-linux.tar.gz"
  [x86_64-linux]="nb-x86_64-linux.tar.gz"
)

binaries='{}'
for system in "${!ASSETS[@]}"; do
  asset="${ASSETS[$system]}"
  url="$(jq -r --arg n "$asset" '.assets[] | select(.name == $n) | .browser_download_url' <<<"$RELEASE")"
  if [[ -z "$url" ]]; then
    echo "error: release $TAG has no asset $asset" >&2
    exit 1
  fi
  hex="$(curl_gh "$url.sha256" | awk '{print $1}')"
  if [[ ! "$hex" =~ ^[0-9a-f]{64}$ ]]; then
    echo "error: bad checksum file for $asset: '$hex'" >&2
    exit 1
  fi
  binaries="$(jq --arg s "$system" --arg u "$url" --arg h "$(to_sri "$hex")" \
    '. + {($s): {url: $u, hash: $h}}' <<<"$binaries")"
  echo "  $system: $asset"
done

# Zig version upstream CI used for this tag
ZIG="$(curl_gh "https://raw.githubusercontent.com/$REPO/$TAG/.github/workflows/ci.yml" |
  awk '/setup-zig/ {f=1} f && /version:/ {print $2; exit}' | tr -d '"'\''')"
if [[ ! "$ZIG" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: could not determine Zig version for $TAG (got '$ZIG')" >&2
  exit 1
fi

SRC_HASH="$(nix --extra-experimental-features 'nix-command flakes' \
  flake prefetch --json "github:$REPO/$TAG" | jq -r .hash)"

jq -n \
  --arg version "$VERSION" \
  --arg tag "$TAG" \
  --arg zig "$ZIG" \
  --arg srcHash "$SRC_HASH" \
  --argjson binaries "$binaries" \
  '{
    version: $version,
    zig: $zig,
    src: {owner: "justrach", repo: "nanobrew", rev: $tag, hash: $srcHash},
    binaries: ($binaries | to_entries | sort_by(.key) | from_entries)
  }' >"$SOURCES"

echo "Updated $SOURCES to $VERSION (zig $ZIG)"
