#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/ModuleCache .build/window-check
xcrun swiftc -Onone -whole-module-optimization -module-cache-path .build/ModuleCache \
    Partsmith/Core/*/*.swift Partsmith/Features/*/*.swift \
    tools/test_window_layout.swift -o .build/window-check/test-window-layout
.build/window-check/test-window-layout
