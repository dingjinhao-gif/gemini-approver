#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

for script in build.sh build-dmg.sh install-app.sh start.sh stop.sh tests/install-tests.sh tests/verify-package.sh; do
    bash -n "$script"
done
for test_script in tests/check-*.sh; do
    if [[ -f "$test_script" ]]; then
        bash "$test_script"
    fi
done
