#!/bin/sh
# Runs the test suite.
#
# With full Xcode installed, plain `swift test` works. With only the Command
# Line Tools, SwiftPM finds the Swift Testing framework for the test target
# but not for its own derived test runner, so we pass the framework search
# path globally and skip XCTest (which the CLT does not ship).
set -eu
cd "$(dirname "$0")/.."

CLT_FRAMEWORKS=/Library/Developer/CommandLineTools/Library/Developer/Frameworks

if [ -d "$CLT_FRAMEWORKS/Testing.framework" ] && ! xcode-select -p 2>/dev/null | grep -q "Xcode.app"; then
    exec swift test --disable-xctest \
        -Xswiftc -F -Xswiftc "$CLT_FRAMEWORKS" \
        "$@"
fi

exec swift test "$@"
