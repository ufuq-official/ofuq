#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
swiftc -swift-version 5 -parse-as-library \
  Ksign/Views/Settings/Certificates/CertificateImportSelection.swift \
  Ksign/Utilities/CertificateReader/CertificateReader.swift \
  Ksign/Utilities/CertificateReader/Models/CertificateModel.swift \
  Ksign/Utilities/AnyCodable.swift Tests/CertificateImport/ImportChecks.swift \
  -o "$folder/check"
"$folder/check"
