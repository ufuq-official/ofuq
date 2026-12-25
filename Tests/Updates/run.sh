#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
swiftc -swift-version 5 -parse-as-library Ksign/Backend/Ofuq/OfuqUpdatePolicy.swift Tests/Updates/PolicyChecks.swift -o "$folder/updates"
"$folder/updates" updates/ios.json
