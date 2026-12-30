#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache .build/number-alignment
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
core_sources=(Partsmith/Core/DocumentModel/*.swift Partsmith/Core/Detection/*.swift
              Partsmith/Core/Layout/*.swift Partsmith/Core/Export/*.swift)
xcrun swiftc -Onone -whole-module-optimization -module-cache-path .build/ModuleCache \
  "${core_sources[@]}" tools/test_number_alignment.swift -o .build/number-alignment/check
.build/number-alignment/check
