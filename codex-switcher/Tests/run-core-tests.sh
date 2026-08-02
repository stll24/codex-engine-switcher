#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_DIR=$(dirname -- "$SCRIPT_DIR")
TEST_TMP=$(mktemp -d /tmp/codex-switcher-tests.XXXXXX)
trap 'rm -rf "$TEST_TMP"' EXIT HUP INT TERM

xcrun swiftc \
  "$PROJECT_DIR/Core/SwitcherCore.swift" \
  "$SCRIPT_DIR/SwitcherCoreSelfTests.swift" \
  -o "$TEST_TMP/SwitcherCoreSelfTests"

"$TEST_TMP/SwitcherCoreSelfTests"
