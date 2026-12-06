#!/usr/bin/env bash
# Update pkgs/nanobrew/sources.json to a nanobrew release (default: latest).
set -euo pipefail

REPO="justrach/nanobrew"
SOURCES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../pkgs/nanobrew/sources.json"
for cmd in curl jq nix; do
  command -v "$cmd" >/dev/null || { echo "error: $cmd is required" >&2; exit 1; }
done

curl_gh() {
  local auth=()
  [[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  curl -fsSL --retry 3 "${auth[@]}" "$@"
}

if [[ $# -ge 1 ]]; then
  RELEASE_URL="https://api.github.com/repos/$REPO/releases/tags/v${1#v}"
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

binaries='{}'
for pair in \
  "aarch64-darwin:nb-arm64-apple-darwin.tar.gz" \
  "aarch64-linux:nb-aarch64-linux.tar.gz" \
  "x86_64-linux:nb-x86_64-linux.tar.gz"; do
  system="${pair%%:*}"
  asset="${pair#*:}"
  url="$(jq -r --arg n "$asset" '.assets[] | select(.name == $n) | .browser_download_url' <<<"$RELEASE")"
  [[ -n "$url" ]] || { echo "error: release $TAG has no asset $asset" >&2; exit 1; }
  hex="$(curl_gh "$url.sha256" | awk '{print $1}')"
  [[ "$hex" =~ ^[0-9a-f]{64}$ ]] || { echo "error: bad checksum for $asset: '$hex'" >&2; exit 1; }
  sri="$(nix --extra-experimental-features nix-command hash convert --hash-algo sha256 --to sri "$hex")"
  binaries="$(jq --arg s "$system" --arg u "$url" --arg h "$sri" '. + {($s): {url: $u, hash: $h}}' <<<"$binaries")"
  echo "  $system: $asset"
done

ZIG="$(curl_gh "https://raw.githubusercontent.com/$REPO/$TAG/.github/workflows/ci.yml" |
  awk '/setup-zig/ {f=1} f && /version:/ {print $2; exit}' | tr -d '"'\''')"
[[ "$ZIG" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: bad Zig version '$ZIG'" >&2; exit 1; }
SRC_HASH="$(nix --extra-experimental-features 'nix-command flakes' flake prefetch --json "github:$REPO/$TAG" | jq -r .hash)"

jq -n --arg version "$VERSION" --arg tag "$TAG" --arg zig "$ZIG" --arg srcHash "$SRC_HASH" --argjson binaries "$binaries" \
  '{version: $version, zig: $zig, src: {owner: "justrach", repo: "nanobrew", rev: $tag, hash: $srcHash}, binaries: ($binaries | to_entries | sort_by(.key) | from_entries)}' >"$SOURCES"
echo "Updated $SOURCES to $VERSION (zig $ZIG)"
