#!/usr/bin/env bash
# Dry-runs ios/ci_scripts/ci_post_xcodebuild.sh against a throwaway git repository:
# annotated tag on an archive build writes ios/TestFlight/WhatToTest.en-US.txt;
# lightweight tags, missing CI_TAG, or non-archive builds exit 0 without writing notes;
# messages longer than 4,000 characters are truncated cleanly.
# Runs locally and in CI (.github/workflows/ios.yml). Usage: ios/scripts/test-ci-post-xcodebuild.sh
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../.." && pwd)
script="$repo_root/ios/ci_scripts/ci_post_xcodebuild.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

setup_repo() {
    rm -rf "$work/repo" "$work/signed"
    mkdir -p "$work/repo/ios" "$work/signed"
    git -C "$work/repo" init -q
    git -C "$work/repo" config user.name "Test"
    git -C "$work/repo" config user.email "test@example.com"
    echo "hi" > "$work/repo/README.md"
    git -C "$work/repo" add README.md
    git -C "$work/repo" commit -q -m "Initial commit"
}

check() {
    local label=$1
    shift
    if "$@"; then
        echo "ok   $label"
    else
        echo "FAIL $label"
        failures=$((failures + 1))
    fi
}

notes_file="$work/repo/ios/TestFlight/WhatToTest.en-US.txt"

# 1. Annotated tag on archive build writes WhatToTest.en-US.txt
setup_repo
git -C "$work/repo" tag -a ios-v1.2.3 -m $'What’s new:\n- Faster sync\n- Fixed crash on launch\n'
CI_PRIMARY_REPOSITORY_PATH="$work/repo" \
    CI_APP_STORE_SIGNED_APP_PATH="$work/signed" \
    CI_TAG="ios-v1.2.3" \
    "$script" > "$work/out" 2>&1
check "annotated tag creates WhatToTest.en-US.txt" test -f "$notes_file"
check "annotated tag content matches" grep -qF "Faster sync" "$notes_file"

# 2. Lightweight tag skips cleanly
setup_repo
git -C "$work/repo" tag ios-v1.2.4
CI_PRIMARY_REPOSITORY_PATH="$work/repo" \
    CI_APP_STORE_SIGNED_APP_PATH="$work/signed" \
    CI_TAG="ios-v1.2.4" \
    "$script" > "$work/out" 2>&1
check "lightweight tag does not write WhatToTest.en-US.txt" test ! -f "$notes_file"

# 3. Missing CI_TAG skips cleanly
setup_repo
env -u CI_TAG \
    CI_PRIMARY_REPOSITORY_PATH="$work/repo" \
    CI_APP_STORE_SIGNED_APP_PATH="$work/signed" \
    "$script" > "$work/out" 2>&1
check "unset CI_TAG does not write WhatToTest.en-US.txt" test ! -f "$notes_file"

# 4. Non-archive build (unset CI_APP_STORE_SIGNED_APP_PATH) skips cleanly
setup_repo
git -C "$work/repo" tag -a ios-v1.2.5 -m "Release notes"
env -u CI_APP_STORE_SIGNED_APP_PATH \
    CI_PRIMARY_REPOSITORY_PATH="$work/repo" \
    CI_TAG="ios-v1.2.5" \
    "$script" > "$work/out" 2>&1
check "non-archive build does not write WhatToTest.en-US.txt" test ! -f "$notes_file"

# 5. Long message (> 4000 chars) is truncated to <= 4000 chars
setup_repo
long_msg=$(awk 'BEGIN { for (i = 0; i < 4500; i++) printf "a" }')
git -C "$work/repo" tag -a ios-v1.2.6 -m "$long_msg"
CI_PRIMARY_REPOSITORY_PATH="$work/repo" \
    CI_APP_STORE_SIGNED_APP_PATH="$work/signed" \
    CI_TAG="ios-v1.2.6" \
    "$script" > "$work/out" 2>&1
check "long message creates WhatToTest.en-US.txt" test -f "$notes_file"
char_count=$(tr -d '\n' < "$notes_file" | wc -c | tr -d ' ')
check "long message truncated to 4000 chars (got $char_count)" test "$char_count" -le 4000

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "All ci_post_xcodebuild.sh checks passed."
