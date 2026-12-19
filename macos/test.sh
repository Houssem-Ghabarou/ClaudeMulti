#!/bin/bash
# Runs the macOS core tests in a throw-away home folder. Usage: ./macos/test.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d -t claudemulti-test)"
trap 'rm -rf "$tmp"' EXIT
swiftc -swift-version 5 -parse-as-library -D CLAUDEMULTI_DEV -o "$tmp/tests" "$here/Sources/Core.swift" "$here/Tests/main.swift"
CLAUDEMULTI_HOME="$tmp/home" "$tmp/tests" --probe "--probe arg with spaces"
