#!/usr/bin/env bash
# Update bucket/kstep.json to the highest published kSTEP release.
# Usage: update-manifest.sh [--releases-json FILE] [--manifest PATH] [--allow-downgrade]
#   --releases-json FILE  read the release list from FILE instead of the GitHub API (offline tests; skips the checksum cross-check)
#   --manifest PATH       manifest to update (default bucket/kstep.json)
#   --allow-downgrade     accept a lower version than the manifest holds
# Every kSTEP release up to 1.0 is a pre-release and none is "latest", so `gh release view` and Scoop's `checkver.github` find
# nothing. The release LIST is read instead, drafts and non-vMAJOR.MINOR.PATCH tags are ignored, the highest version wins.
# URL and extract_dir are built from the validated version, never copied from API data; the hash is the digest GitHub
# reports for the zip (no download), cross-checked against the published .sha256 file when online.
# Exit 0: updated, unchanged, or no usable release/asset yet. Exit 1: invalid data. Exit 2: usage.
set -euo pipefail

REPO="kstep-lang/kSTEP"
MANIFEST="bucket/kstep.json"
RELEASES_JSON=""
ALLOW_DOWNGRADE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --releases-json) [ "$#" -ge 2 ] || { echo "usage: --releases-json FILE" >&2; exit 2; }; RELEASES_JSON="$2"; shift 2 ;;
    --manifest) [ "$#" -ge 2 ] || { echo "usage: --manifest PATH" >&2; exit 2; }; MANIFEST="$2"; shift 2 ;;
    --allow-downgrade) ALLOW_DOWNGRADE=1; shift ;;
    *) echo "usage: update-manifest.sh [--releases-json FILE] [--manifest PATH] [--allow-downgrade]" >&2; exit 2 ;;
  esac
done

fail() { echo "::error::update-manifest: $*" >&2; exit 1; }
[ -f "$MANIFEST" ] || fail "manifest $MANIFEST not found"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
if [ -n "$RELEASES_JSON" ]; then
  [ -f "$RELEASES_JSON" ] || fail "$RELEASES_JSON not found"
  cp "$RELEASES_JSON" "$TMP/releases.json"
else
  gh api "repos/$REPO/releases?per_page=50" > "$TMP/releases.json" || fail "could not read the release list of $REPO"
fi

# Highest published vMAJOR.MINOR.PATCH (\A..\z: no trailing line break gets through).
BEST="$(jq -c '
  [ .[] | select(.draft == false) | select((.tag_name | type) == "string")
    | select(.tag_name | test("\\Av(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\z"))
    | {version: (.tag_name | ltrimstr("v")), key: (.tag_name | ltrimstr("v") | split(".") | map(tonumber)), assets: .assets} ]
  | sort_by(.key) | last // empty' "$TMP/releases.json")" || fail "unreadable release list"
if [ -z "$BEST" ]; then echo "No release found; nothing to do."; exit 0; fi

VERSION="$(printf '%s' "$BEST" | jq -r .version)"
RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
[[ "$VERSION" =~ $RE ]] || fail "invalid version [$VERSION]"
ASSET="kstep-cli-$VERSION.zip"
DIGEST_JSON="$(printf '%s' "$BEST" | jq -c --arg a "$ASSET" '[.assets[]? | select(.name == $a)] | first // empty')"
if [ -z "$DIGEST_JSON" ]; then echo "No $ASSET on release v$VERSION yet; nothing to do."; exit 0; fi
DIGEST="$(printf '%s' "$DIGEST_JSON" | jq -r '.digest // ""')"
[[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] || fail "unexpected digest [$DIGEST] for $ASSET"
HASH="${DIGEST#sha256:}"

if [ -z "$RELEASES_JSON" ]; then
  SUM="$(curl --proto '=https' --tlsv1.2 --max-filesize 1000 --max-time 30 -fsSL \
    "https://github.com/$REPO/releases/download/v$VERSION/$ASSET.sha256")" || fail "could not fetch $ASSET.sha256"
  [ "$(printf '%s' "$SUM" | awk '{print $1}')" = "$HASH" ] || fail "digest of $ASSET differs from its published .sha256"
fi

CURRENT="$(jq -r .version "$MANIFEST")"
CURRENT_HASH="$(jq -r .hash "$MANIFEST")"
if [ "$CURRENT" != "0.0.0" ] && [ "$ALLOW_DOWNGRADE" = 0 ]; then
  [[ "$CURRENT" =~ $RE ]] || fail "manifest holds an invalid version [$CURRENT]"
  LOWER="$(jq -n --arg a "$VERSION" --arg b "$CURRENT" '($a|split(".")|map(tonumber)) < ($b|split(".")|map(tonumber))')"
  [ "$LOWER" = "false" ] || fail "refusing to downgrade the manifest from $CURRENT to $VERSION (use --allow-downgrade)"
fi
if [ "$CURRENT" = "$VERSION" ] && [ "$CURRENT_HASH" != "$HASH" ]; then
  fail "release v$VERSION changed its zip (hash differs from the manifest); refusing to follow"
fi

jq --indent 2 --arg v "$VERSION" --arg h "$HASH" --arg repo "$REPO" '
  del(.["##"])
  | .version = $v
  | .url = "https://github.com/\($repo)/releases/download/v\($v)/kstep-cli-\($v).zip"
  | .hash = $h
  | .extract_dir = "kstep-cli-\($v)"' "$MANIFEST" > "$TMP/new.json"
if cmp -s "$TMP/new.json" "$MANIFEST"; then
  echo "unchanged ($VERSION)"
  exit 0
fi
cp "$TMP/new.json" "$MANIFEST.tmp"
mv "$MANIFEST.tmp" "$MANIFEST"
echo "Manifest now at $VERSION ($HASH)"
