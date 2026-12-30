#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$tmp/cache" -parse-as-library gui/Catalog.swift gui/Companion.swift tests/gui-checks.swift -o "$tmp/check"
"$tmp/check" "${1:-gui/Locales}"
