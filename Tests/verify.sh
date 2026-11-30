#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR%/}/Lastre-check.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -O -swift-version 6 -parse-as-library \
    App/Models.swift App/Scanner.swift App/FileOperations.swift App/Diagnostics.swift App/LocalModels.swift App/SystemStorage.swift \
    Tests/Verification.swift -o "$scratch/verify"
"$scratch/verify"
