#!/usr/bin/env bash
# Dry-runs ios/ci_scripts/ci_post_clone.sh against throwaway copies of the Xcode project: a valid
# team ID patches every build configuration; anything else exits non-zero; the ID is never printed.
# Runs locally and in CI (.github/workflows/ios.yml). Usage: ios/scripts/test-ci-post-clone.sh
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../.." && pwd)
script="$repo_root/ios/ci_scripts/ci_post_clone.sh"
placeholder='DEVELOPMENT_TEAM = "";'
expected=$(grep -cF "$placeholder" "$repo_root/ios/Badger.xcodeproj/project.pbxproj")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# A fresh fake repo with only the project file, so the real checkout is never touched.
copy() {
    rm -rf "$work/repo"
    mkdir -p "$work/repo/ios"
    cp -R "$repo_root/ios/Badger.xcodeproj" "$work/repo/ios/"
}

# run <label> <expected: pass|fail> <team id or "-" for unset>
run() {
    local label=$1 want=$2 id=$3 status=0
    if [ "$id" = "-" ]; then
        env -u APPLE_TEAM_ID CI_PRIMARY_REPOSITORY_PATH="$work/repo" "$script" > "$work/out" 2>&1 || status=$?
    else
        CI_PRIMARY_REPOSITORY_PATH="$work/repo" APPLE_TEAM_ID="$id" "$script" > "$work/out" 2>&1 || status=$?
    fi
    local ok=1
    if [ "$want" = pass ] && [ "$status" -ne 0 ]; then ok=0; fi
    if [ "$want" = fail ] && [ "$status" -eq 0 ]; then ok=0; fi
    if [ "$id" != "-" ] && [ -n "$id" ] && grep -qF "$id" "$work/out"; then
        echo "FAIL $label: output contains the team ID"
        ok=0
    fi
    if [ "$ok" -eq 1 ]; then
        echo "ok   $label (exit $status)"
    else
        echo "FAIL $label (exit $status, wanted $want): $(cat "$work/out")"
        failures=$((failures + 1))
    fi
}

# check <label> <command...>: passes when the command succeeds.
check() {
    local label=$1
    shift
    if "$@"; then echo "ok   $label"; else echo "FAIL $label"; failures=$((failures + 1)); fi
}

valid=ABCDE12345

copy
run "valid ID" pass "$valid"
pbx="$work/repo/ios/Badger.xcodeproj/project.pbxproj"
check "0 placeholders left" [ "$(grep -cF "$placeholder" "$pbx" || true)" -eq 0 ]
check "all $expected configs patched" [ "$(grep -cF "DEVELOPMENT_TEAM = $valid;" "$pbx")" -eq "$expected" ]
run "already patched" fail "$valid"

for bad in abc ABCDE123456 abcde12345 "ABCDE 1234" ""; do
    copy
    run "malformed '${bad}'" fail "$bad"
    check "malformed '${bad}' left project untouched" cmp -s "$pbx" "$repo_root/ios/Badger.xcodeproj/project.pbxproj"
done

copy
run "missing APPLE_TEAM_ID" fail -

copy
rm "$pbx"
run "missing pbxproj" fail "$valid"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "All ci_post_clone.sh checks passed ($expected build configurations)."
