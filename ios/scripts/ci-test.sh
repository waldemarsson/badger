#!/bin/bash
# CI: runs a test plan on the simulator $UDID, then runs once more every UI test that didn't pass:
# those that failed, and those that never finished because the test runner restarted or died, which
# xcodebuild's own -retry-tests-on-failure forgets. A failed unit test is red at once.
# The job summary lists each UI test's time and names the tests that needed their second run.
#
# Usage: UDID=<simulator> ios/scripts/ci-test.sh <test plan> [xcodebuild arguments]
set -euo pipefail

plan=$1
shift
results=ios-tests
rm -rf "$results"
mkdir -p "$results"

# run <name> [xcodebuild arguments]. Serial: with parallel clones, a UI test's app launch competes with
# the other clones on the runner and times out.
run() {
    local name=$1
    shift
    xcodebuild test-without-building \
        -project ios/Badger.xcodeproj \
        -scheme Badger \
        -testPlan "$plan" \
        -destination "platform=iOS Simulator,id=$UDID" \
        -parallel-testing-enabled NO \
        -resultBundlePath "$results/$name.xcresult" \
        "$@"
}

# tests <name>: [{id, ui, result, seconds, message}] of a run; empty when it left no readable results.
tests() {
    xcrun xcresulttool get test-results tests --compact --path "$results/$1.xcresult" | jq -c '
        [.. | objects | select(.nodeType == "UI test bundle" or .nodeType == "Unit test bundle")
         | (.nodeType == "UI test bundle") as $ui
         | .. | objects | select(.nodeType == "Test Case")
         | {id: (.nodeIdentifierURL | sub("^test://com.apple.xcode/[^/]+/"; "")), $ui, result,
            seconds: ((.durationInSeconds // 0) | round),
            message: (first(.children[]? | select(.nodeType == "Failure Message") | .name) // "")}]' ||
        echo '[]'
}

summary() {
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then tee -a "$GITHUB_STEP_SUMMARY"; else cat; fi
}

status=0
run first "$@" || status=$?
first=$(tests first)
retry='[]'

if [ "$status" -ne 0 ]; then
    if jq -e 'any(.[]; (.ui | not) and .result == "Failed")' <<< "$first" > /dev/null; then
        echo "::error::A unit test failed; the UI tests are not retried"
    else
        # Skipping what passed, rather than naming what failed, also covers tests that never started.
        skip=()
        while IFS= read -r id; do skip+=("-skip-testing:$id"); done < <(
            jq -r '.[] | select(.ui and (.result == "Passed" or .result == "Skipped")) | .id' <<< "$first")
        echo "Running the UI tests that didn't pass once more"
        status=0
        run retry "$@" ${skip[@]+"${skip[@]}"} || status=$?
        retry=$(tests retry)
        # Uploaded even when the job ends green: it is the only trace of the flake.
        if [ -n "${GITHUB_ENV:-}" ]; then echo "UI_TESTS_RETRIED=1" >> "$GITHUB_ENV"; fi
    fi
fi

jq -rn --arg plan "$plan" --argjson first "$first" --argjson retry "$retry" '
    def cell: gsub("[\\n|]"; " ") | .[0:200];
    ($first | map(select(.ui))) as $first | ($retry | map(select(.ui))) as $retry
    | "### UI tests (\($plan))",
      (if ($retry | length) > 0 then
          "", "**Needed a second run:**", "",
          ($retry[] | .id as $id | (first($first[] | select(.id == $id)) // null) as $before
           | "- `\($id)`: \(if $before then "failed" else "did not finish" end), then \(.result | ascii_downcase)"
             + (if ($before.message // "") != "" then ". First: \($before.message | cell)" else "" end))
       else empty end),
      "", "| Test | Result | Seconds |", "| --- | --- | --- |",
      (($first | map(select(.id as $id | any($retry[]; .id == $id) | not))) + $retry | sort_by(.id)[]
       | "| `\(.id)` | \(.result) | \(.seconds) |")' | summary

exit "$status"
