#!/bin/bash
# Runs the automated test suite (Swift Testing).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/sdk_env.sh
swift test "$@"
