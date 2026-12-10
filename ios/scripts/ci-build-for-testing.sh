#!/bin/bash
# CI: builds the app and tests for the generic simulator, then boots a simulator and waits until it
# has booted. In this order, not overlapped: on a 3-vCPU runner they slow each other down, and a
# compile error fails before the boot. Booting it ourselves before testing avoids xcodebuild's 120 s
# "lockdown" timeout on a simulator that is still starting. Exports UDID to later steps.
#
# The simulator is discovered, not hardcoded, so a runner image update can't break CI:
#   runtime: the newest available iOS runtime, preferring the plain `iOS-X-Y` identifier over
#            device-specific variants of the same version (e.g. `iOS-27-2-iPhone19-4`);
#   device:  the first available `iPhone <number>` on it, else any available iPhone.
# Overrides: BADGER_SIM_UDID, or BADGER_SIM_RUNTIME (identifier, e.g. iOS-27-2) + BADGER_SIM_DEVICE
# (name, e.g. "iPhone 17"). BADGER_SIM_DISCOVER_ONLY=1 prints the choice and exits without building.
set -euo pipefail

runtimes_json=$(xcrun simctl list runtimes available --json)
devices_json=$(xcrun simctl list devices available --json)
found_runtimes=$(jq -r '[.runtimes[] | select(.platform == "iOS") | .identifier] | join(", ")' <<< "$runtimes_json")

if [ -n "${BADGER_SIM_UDID:-}" ]; then
    udid=$(jq -r --arg u "$BADGER_SIM_UDID" '[.devices[][] | select(.udid == $u)] | .[0].udid // empty' <<< "$devices_json")
    wanted="device $BADGER_SIM_UDID"
else
    if [ -n "${BADGER_SIM_RUNTIME:-}" ]; then
        runtime="com.apple.CoreSimulator.SimRuntime.${BADGER_SIM_RUNTIME#com.apple.CoreSimulator.SimRuntime.}"
    else
        runtime=$(jq -r '
          [.runtimes[] | select(.platform == "iOS" and .isAvailable)]
          | sort_by([(.version | split(".") | map(tonumber)),
                     (.identifier | test("\\.iOS-[0-9]+-[0-9]+$"))])
          | last | .identifier // empty' <<< "$runtimes_json")
    fi
    if [ -n "${BADGER_SIM_DEVICE:-}" ]; then
        udid=$(jq -r --arg r "$runtime" --arg d "$BADGER_SIM_DEVICE" '
          .devices[$r] // [] | map(select(.name == $d and .isAvailable)) | .[0].udid // empty' <<< "$devices_json")
        wanted="'$BADGER_SIM_DEVICE' on ${runtime:-no iOS runtime}"
    else
        udid=$(jq -r --arg r "$runtime" '
          .devices[$r] // [] | map(select(.isAvailable and (.name | startswith("iPhone"))))
          | ((map(select(.name | test("^iPhone [0-9]+$"))) + .) | .[0].udid // empty)' <<< "$devices_json")
        wanted="an iPhone on ${runtime:-no iOS runtime}"
    fi
fi

if [ -z "$udid" ]; then
    echo "::error::No available simulator: looked for $wanted. iOS runtimes found: ${found_runtimes:-none}"
    exit 1
fi
name=$(jq -r --arg u "$udid" '[.devices | to_entries[] | .key as $r | .value[] | select(.udid == $u) | "\(.name) (\($r | sub(".*SimRuntime."; "")))"] | .[0]' <<< "$devices_json")
echo "Simulator: $name $udid"
if [ "${BADGER_SIM_DISCOVER_ONLY:-}" = 1 ]; then exit 0; fi

# The generic simulator, so the build never waits on a device; ARCHS=arm64, because a generic
# build would also compile x86_64 for nothing.
start=$SECONDS
xcodebuild build-for-testing \
    -project ios/Badger.xcodeproj \
    -scheme Badger \
    -destination "generic/platform=iOS Simulator" \
    ARCHS=arm64 \
    -quiet
echo "Built in $((SECONDS - start)) s"

# Exported only now: the shutdown step runs only once there is a simulator to shut down.
if [ -n "${GITHUB_ENV:-}" ]; then echo "UDID=$udid" >> "$GITHUB_ENV"; fi
start=$SECONDS
xcrun simctl boot "$udid" || true
xcrun simctl bootstatus "$udid" -b
echo "Booted in $((SECONDS - start)) s"
