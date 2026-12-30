#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache .build/combined-ui-check
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
core_sources=(Partsmith/Core/DocumentModel/*.swift Partsmith/Core/Detection/*.swift
              Partsmith/Core/Layout/*.swift Partsmith/Core/Export/*.swift)
xcrun swiftc -Onone -whole-module-optimization -module-cache-path .build/ModuleCache \
  "${core_sources[@]}" Partsmith/Features/PartsSidebar/PartsSidebarView.swift \
  Partsmith/Features/Inspector/InspectorView.swift \
  tools/test_combined_parts_ui.swift -o .build/combined-ui-check/test-combined-parts-ui
.build/combined-ui-check/test-combined-parts-ui
