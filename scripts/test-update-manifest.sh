#!/usr/bin/env bash
# Offline self-test of update-manifest.sh and check-manifest.sh (fixtures only, no network). Prints "PASS n/n" or exits 1.
# shellcheck disable=SC2319  # `[ ... ]; check "..." $?` is the intended pattern: $? is the test result
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
U="$HERE/update-manifest.sh"
C="$HERE/check-manifest.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
TOTAL=0; PASSED=0
check() { TOTAL=$((TOTAL + 1)); if [ "$2" -eq 0 ]; then PASSED=$((PASSED + 1)); else echo "FAIL: $1" >&2; fi; }
expect_rc() { local name="$1" want="$2"; shift 2; "$@" >"$WORK/out" 2>"$WORK/err"; local rc=$?; [ "$rc" -eq "$want" ]; check "$name (rc=$rc, want $want)" $?; }
contains() { grep -qF -- "$2" "$1"; }
H1=$(printf 'a%.0s' $(seq 64)); H2=$(printf 'b%.0s' $(seq 64)); H3=$(printf 'c%.0s' $(seq 64))

# rel <tag> <draft> <version-for-asset|-> <digest|->
rel() {
  local tag="$1" draft="$2" av="$3" dg="$4"
  if [ "$av" = "-" ]; then
    jq -n --arg t "$tag" --argjson d "$draft" '{tag_name:$t, draft:$d, prerelease:true, assets:[]}'
  else
    jq -n --arg t "$tag" --argjson d "$draft" --arg n "kstep-cli-$av.zip" --arg g "$dg" \
      '{tag_name:$t, draft:$d, prerelease:true, assets:[{name:$n, digest:$g}, {name:($n+".sha256"), digest:"sha256:x"}]}'
  fi
}
list() { jq -s . ; }   # stdin: JSON objects -> array
# The bucket manifest moves with every release; the tests start from the placeholder version regardless.
fresh() { jq --indent 2 '.version = "0.0.0"' "$ROOT/bucket/kstep.json" > "$WORK/m.json"; }

# 1. happy path from the placeholder
rel v0.5.0 false 0.5.0 "sha256:$H1" | list > "$WORK/r1.json"
fresh
expect_rc "happy path from the placeholder" 0 bash "$U" --releases-json "$WORK/r1.json" --manifest "$WORK/m.json"
[ "$(jq -r .version "$WORK/m.json")" = "0.5.0" ] && [ "$(jq -r .hash "$WORK/m.json")" = "$H1" ]; check "version and hash updated" $?
[ "$(jq -r .url "$WORK/m.json")" = "https://github.com/kstep-lang/kSTEP/releases/download/v0.5.0/kstep-cli-0.5.0.zip" ]; check "url built from the version" $?
[ "$(jq -r .extract_dir "$WORK/m.json")" = "kstep-cli-0.5.0" ]; check "extract_dir built from the version" $?
[ "$(jq -r '.["##"] // "none"' "$WORK/m.json")" = "none" ]; check "placeholder note removed" $?
expect_rc "result passes check-manifest" 0 bash "$C" "$WORK/m.json"
# 2. idempotent
cp "$WORK/m.json" "$WORK/m.before"
expect_rc "idempotent second run" 0 bash "$U" --releases-json "$WORK/r1.json" --manifest "$WORK/m.json"
contains "$WORK/out" "unchanged"; check "reports unchanged" $?
cmp -s "$WORK/m.before" "$WORK/m.json"; check "no byte changed" $?
# 3. highest of several pre-releases (0.10.0 > 0.9.0 > 0.2.0), numeric not lexical
{ rel v0.9.0 false 0.9.0 "sha256:$H1"; rel v0.10.0 false 0.10.0 "sha256:$H2"; rel v0.2.0 false 0.2.0 "sha256:$H3"; } | list > "$WORK/r3.json"
fresh; expect_rc "highest version wins" 0 bash "$U" --releases-json "$WORK/r3.json" --manifest "$WORK/m.json"
[ "$(jq -r .version "$WORK/m.json")" = "0.10.0" ] && [ "$(jq -r .hash "$WORK/m.json")" = "$H2" ]; check "0.10.0 beats 0.9.0" $?
# 4. draft ignored
{ rel v0.9.0 false 0.9.0 "sha256:$H1"; rel v0.10.0 true 0.10.0 "sha256:$H2"; } | list > "$WORK/r4.json"
fresh; bash "$U" --releases-json "$WORK/r4.json" --manifest "$WORK/m.json" >/dev/null 2>&1
[ "$(jq -r .version "$WORK/m.json")" = "0.9.0" ]; check "draft release ignored" $?
# 5. suffix tags and injection tags ignored
{ rel v0.9.0 false 0.9.0 "sha256:$H1"; rel v1.0.0-rc1 false 1.0.0-rc1 "sha256:$H2"; rel 'v1.0.0";x' false 1.0.0 "sha256:$H2"; rel $'v2.0.0\nx' false 2.0.0 "sha256:$H2"; rel v01.0.0 false 01.0.0 "sha256:$H2"; } | list > "$WORK/r5.json"
fresh; expect_rc "suffix and injection tags ignored" 0 bash "$U" --releases-json "$WORK/r5.json" --manifest "$WORK/m.json"
[ "$(jq -r .version "$WORK/m.json")" = "0.9.0" ]; check "only the clean tag is taken" $?
# 6. asset missing -> exit 0, no change
rel v0.6.0 false - - | list > "$WORK/r6.json"
fresh; cp "$WORK/m.json" "$WORK/m.before"
expect_rc "asset missing is not an error" 0 bash "$U" --releases-json "$WORK/r6.json" --manifest "$WORK/m.json"
cmp -s "$WORK/m.before" "$WORK/m.json"; check "asset missing leaves the manifest alone" $?
# 7. bad digests -> exit 1, no change
for bad in "sha256:$(printf 'A%.0s' $(seq 64))" "sha256:abc" "sha1:$H1" "$H1" ""; do
  rel v0.6.0 false 0.6.0 "$bad" | list > "$WORK/r7.json"
  fresh; cp "$WORK/m.json" "$WORK/m.before"
  expect_rc "bad digest [$bad]" 1 bash "$U" --releases-json "$WORK/r7.json" --manifest "$WORK/m.json"
  cmp -s "$WORK/m.before" "$WORK/m.json"; check "bad digest leaves the manifest alone" $?
done
jq -n '[{tag_name:"v0.6.0",draft:false,prerelease:true,assets:[{name:"kstep-cli-0.6.0.zip"}]}]' > "$WORK/r7b.json"
fresh; expect_rc "missing digest field" 1 bash "$U" --releases-json "$WORK/r7b.json" --manifest "$WORK/m.json"
# 8. downgrade
fresh; bash "$U" --releases-json "$WORK/r3.json" --manifest "$WORK/m.json" >/dev/null 2>&1   # at 0.10.0
rel v0.9.0 false 0.9.0 "sha256:$H1" | list > "$WORK/r8.json"
expect_rc "downgrade refused" 1 bash "$U" --releases-json "$WORK/r8.json" --manifest "$WORK/m.json"
contains "$WORK/err" "downgrade"; check "downgrade message" $?
expect_rc "downgrade allowed with the flag" 0 bash "$U" --releases-json "$WORK/r8.json" --manifest "$WORK/m.json" --allow-downgrade
[ "$(jq -r .version "$WORK/m.json")" = "0.9.0" ]; check "downgrade applied with the flag" $?
# 9. same version, changed zip
rel v0.9.0 false 0.9.0 "sha256:$H2" | list > "$WORK/r9.json"
expect_rc "changed zip of the same version refused" 1 bash "$U" --releases-json "$WORK/r9.json" --manifest "$WORK/m.json"
# 10. empty list, usage, missing manifest
echo '[]' > "$WORK/r10.json"
fresh; expect_rc "empty release list" 0 bash "$U" --releases-json "$WORK/r10.json" --manifest "$WORK/m.json"
expect_rc "unknown option" 2 bash "$U" --bogus
expect_rc "missing manifest" 1 bash "$U" --releases-json "$WORK/r1.json" --manifest "$WORK/none.json"
# 11. check-manifest negatives
fresh; bash "$U" --releases-json "$WORK/r1.json" --manifest "$WORK/m.json" >/dev/null 2>&1
for edit in '.hash = "xyz"' '.url = "https://evil.example/kstep-cli-0.5.0.zip"' '.extract_dir = "other"' '.depends = "java/openjdk"' \
            '.bin = ["bin\\kstep-cli.bat"]' '.version = "v0.5.0"' '.checkver = {"github": "https://github.com/kstep-lang/kSTEP"}' 'del(.license)'; do
  jq "$edit" "$WORK/m.json" > "$WORK/bad.json"
  expect_rc "check-manifest rejects [$edit]" 1 bash "$C" "$WORK/bad.json"
done
echo "PASS $PASSED/$TOTAL"
[ "$PASSED" -eq "$TOTAL" ]
