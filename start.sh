#!/bin/bash
# 启动自动批准监视器（带崩溃自动重启）
cd "$(dirname "$0")"
if pgrep -f 'gemini-approver/gemini_v3' >/dev/null; then echo "already running"; exit 0; fi
[ -x ./gemini_v3 ] || ./build.sh
nohup bash -c 'while true; do ./gemini_v3 >> gemini_v3.log 2>&1; echo "[$(date "+%H:%M:%S")] WATCHER_DIED restart" >> gemini_v3.log; sleep 2; done' >/dev/null 2>&1 &
echo "started, log: $(pwd)/gemini_v3.log"
