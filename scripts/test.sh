#!/bin/bash
# Physics checks need only Command Line Tools; the app tests need XCTest, which ships with Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
swift run --configuration release -debug-info-format none SnowCoreChecks "$@"
if xcrun --find xctest >/dev/null 2>&1; then
    swift test
else
    echo "Xcode not found: app tests skipped."
fi
