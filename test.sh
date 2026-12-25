#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
xcrun swiftc -swift-version 5 -parse-as-library -O -whole-module-optimization Sources/{Motion,Model,Store,Report,Layout,Backup}.swift Tests/StatsTests.swift -o .build/tests
.build/tests
