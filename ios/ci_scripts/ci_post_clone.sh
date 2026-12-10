#!/usr/bin/env bash
# Xcode Cloud post-clone step: sets the signing team for the build.
#
# DEVELOPMENT_TEAM stays "" in git (public repo, AGENTS.md), so Xcode Cloud reads the team from
# the secret workflow variable APPLE_TEAM_ID and patches project.pbxproj in its own clone.
# Never prints the team ID. Tested by ios/scripts/test-ci-post-clone.sh; manual dry run against a
# copy (see docs/ios-setup.md):
#
#   CI_PRIMARY_REPOSITORY_PATH=<copy of repo> APPLE_TEAM_ID=ABCDE12345 ios/ci_scripts/ci_post_clone.sh
set -euo pipefail

fail() {
    echo "ci_post_clone.sh: $*" >&2
    exit 1
}

repo_root="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/../.." && pwd)}"
pbxproj="$repo_root/ios/Badger.xcodeproj/project.pbxproj"
placeholder='DEVELOPMENT_TEAM = "";'

team_id="${APPLE_TEAM_ID:-}"
[ -n "$team_id" ] || fail "APPLE_TEAM_ID is not set; add it as a secret environment variable in the Xcode Cloud workflow."

# C locale so [A-Z] is ASCII only; unquoted regex, since bash 3.2 matches a quoted one literally.
export LC_ALL=C
if ! [[ $team_id =~ ^[A-Z0-9]{10}$ ]]; then
    fail "APPLE_TEAM_ID must be 10 uppercase letters or digits (value not shown)."
fi

[ -f "$pbxproj" ] || fail "project file not found: $pbxproj"

count=$(grep -cF "$placeholder" "$pbxproj" || true)
[ "$count" -gt 0 ] || fail "no '$placeholder' lines in $pbxproj; was a team committed or the format changed?"

tmp_file=$(mktemp "$pbxproj.XXXXXX")
trap 'rm -f "${tmp_file:-}"' EXIT
# The ID is validated as [A-Z0-9], so it is safe inside the sed replacement.
sed "s/DEVELOPMENT_TEAM = \"\";/DEVELOPMENT_TEAM = $team_id;/" "$pbxproj" > "$tmp_file"

remaining=$(grep -cF "$placeholder" "$tmp_file" || true)
[ "$remaining" -eq 0 ] || fail "$remaining '$placeholder' lines left after patching."

mv "$tmp_file" "$pbxproj"
echo "ci_post_clone.sh: set DEVELOPMENT_TEAM in $count build configurations."
