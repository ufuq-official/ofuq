#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
swiftc -swift-version 5 -O -parse-as-library \
  Ksign/Utilities/SmartIcons/{IconMatching,IconValidator,IconHTTP,IconCache,IconRequestQueue,IconResolver}.swift \
  Tests/SmartIcons/Run.swift -o "$dir/check"
"$dir/check"
