#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
source scripts/swift-sources.sh

for lang in en zh-Hans; do
    plutil -lint "resources/$lang.lproj/"Localizable.{strings,stringsdict}
done
python3 -B tests/check-localization.py
temp=$(mktemp -d "${TMPDIR:-/tmp}/approver-locale.XXXXXX")
trap 'rm -rf -- "$temp"' EXIT
swiftc -parse-as-library -D LOCALIZATION_TESTING "${localization_sources[@]}" tests/LocalizationTests.swift -o "$temp/check"
for language in en zh-Hans; do
    GEMINI_TEST_LANGUAGE="$language" "$temp/check"
done
