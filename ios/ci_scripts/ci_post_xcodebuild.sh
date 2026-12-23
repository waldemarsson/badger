#!/usr/bin/env bash
# Xcode Cloud post-xcodebuild step: writes TestFlight "What to Test" notes from the
# annotated git tag message when archiving a tag-triggered build.
#
# Tested by ios/scripts/test-ci-post-xcodebuild.sh.
set -euo pipefail

repo_root="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/../.." && pwd)}"

if [ -z "${CI_APP_STORE_SIGNED_APP_PATH:-}" ] || [ ! -d "${CI_APP_STORE_SIGNED_APP_PATH}" ]; then
    echo "ci_post_xcodebuild.sh: not an App Store archive build; skipping TestFlight notes."
    exit 0
fi

tag="${CI_TAG:-}"
if [ -z "$tag" ]; then
    echo "ci_post_xcodebuild.sh: CI_TAG is unset; skipping TestFlight notes."
    exit 0
fi

# Lightweight tags have no annotation (git tag -l --format='%(contents)' prints the commit
# subject for lightweight tags, so check the object type first).
read_annotated_tag_message() {
    local obj_type
    obj_type=$(git -C "$repo_root" cat-file -t "refs/tags/$tag" 2>/dev/null || true)
    if [ "$obj_type" = "tag" ]; then
        git -C "$repo_root" tag -l --format='%(contents)' "$tag" 2>/dev/null || true
    fi
}

notes=$(read_annotated_tag_message)
if [ -z "$notes" ]; then
    # Shallow tag checkouts may not have the tag object locally; try fetching just this tag.
    git -C "$repo_root" fetch --no-tags --depth=1 origin "refs/tags/$tag:refs/tags/$tag" >/dev/null 2>&1 || true
    notes=$(read_annotated_tag_message)
fi

# Trim leading/trailing blank lines.
notes=$(printf '%s\n' "$notes" | awk '
    NF { if (!started) { started = 1 } else { while (blanks > 0) { print ""; blanks-- } } print; next }
    started { blanks++ }
')

if [ -z "$notes" ]; then
    echo "ci_post_xcodebuild.sh: tag '$tag' has no annotated release notes; skipping TestFlight notes."
    exit 0
fi

# TestFlight enforces a 4,000-character limit on "What to Test".
if [ "${#notes}" -gt 4000 ]; then
    notes="${notes:0:3997}..."
fi

testflight_dir="$repo_root/ios/TestFlight"
mkdir -p "$testflight_dir"
printf '%s\n' "$notes" > "$testflight_dir/WhatToTest.en-US.txt"
echo "ci_post_xcodebuild.sh: wrote TestFlight notes for '$tag' to $testflight_dir/WhatToTest.en-US.txt (${#notes} chars)."
