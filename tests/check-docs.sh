#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

python3 -B tests/check-docs.py
bash examples/run.sh
