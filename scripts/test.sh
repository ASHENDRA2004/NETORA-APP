#!/bin/bash
# Runs the automated test suite (Swift Testing).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/sdk_env.sh
# Newer Command Line Tools ship the Swift Testing macro plugin in a sub-folder that `swift test` doesn't search.
PLUGINS=()
TESTING_PLUGINS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
if ! xcode-select -p 2>/dev/null | grep -q "\.app/" && [[ -d "$TESTING_PLUGINS" ]]; then
    PLUGINS=(-Xswiftc -plugin-path -Xswiftc "$TESTING_PLUGINS")
fi
swift test ${PLUGINS[@]+"${PLUGINS[@]}"} "$@"
