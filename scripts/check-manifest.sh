#!/usr/bin/env bash
# Structural check of the Scoop manifest. Usage: check-manifest.sh [PATH]  (default bucket/kstep.json)
# Not a replacement for Scoop's own schema check (check-jsonschema is used only if installed).
# Exit 0 ok (a placeholder gives a warning), 1 invalid.
set -euo pipefail

M="${1:-bucket/kstep.json}"
fail() { echo "::error::check-manifest: $*" >&2; exit 1; }
[ -f "$M" ] || fail "$M not found"
jq -e . "$M" >/dev/null 2>&1 || fail "$M is not valid JSON"

str() { jq -r --arg k "$1" '.[$k] | if type == "string" then . else "" end' "$M"; }
V="$(str version)"
[[ "$V" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "version [$V] is not MAJOR.MINOR.PATCH"
HASH="$(str hash)"
[[ "$HASH" =~ ^[0-9a-f]{64}$ ]] || fail "hash is not 64 lower-case hex digits"
[ "$(str url)" = "https://github.com/kstep-lang/kSTEP/releases/download/v$V/kstep-cli-$V.zip" ] || fail "url does not match version $V"
[ "$(str extract_dir)" = "kstep-cli-$V" ] || fail "extract_dir does not match version $V"
[ "$(str depends)" = "java/temurin21-jre" ] || fail "depends must be java/temurin21-jre"
[ "$(str license)" = "Apache-2.0" ] || fail "license must be Apache-2.0"
[ -n "$(str description)" ] && [ -n "$(str homepage)" ] || fail "description and homepage are required"
jq -e '.bin == [["bin\\kstep-cli.bat", "kstep"]]' "$M" >/dev/null || fail "bin must alias bin\\kstep-cli.bat to kstep"
jq -e '.autoupdate.url == "https://github.com/kstep-lang/kSTEP/releases/download/v$version/kstep-cli-$version.zip"
       and .autoupdate.extract_dir == "kstep-cli-$version"' "$M" >/dev/null || fail "autoupdate block is wrong"
jq -e '.checkver.jsonpath == "$[0].tag_name"' "$M" >/dev/null || fail "checkver must read the release list, not releases/latest"
if command -v check-jsonschema >/dev/null 2>&1 && [ -f "${SCOOP_SCHEMA:-}" ]; then
  check-jsonschema --schemafile "$SCOOP_SCHEMA" "$M" || fail "schema validation failed"
fi
if [ "$V" = "0.0.0" ]; then
  echo "::warning::$M is still the placeholder (0.0.0, all-zero hash): do not install."
fi
echo "OK: $M (version $V)"
