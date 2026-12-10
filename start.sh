#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")"

script="$PWD/start.sh"
state="$PWD/.gemini_v3-state"
pid_file="$state/monitor.pid"
log="$PWD/gemini_v3.log"
mkdir -p "$state"

if [[ ${1-} == --supervise ]]; then
    exit_supervisor() {
        local child
        for child in $(jobs -p); do
            kill "$child" 2>/dev/null || true
            wait "$child" 2>/dev/null || true
        done
        if [[ $(cat "$pid_file" 2>/dev/null || true) == "$$" ]]; then
            rm -f "$pid_file"
        fi
    }
    trap exit_supervisor EXIT
    trap 'exit 0' INT TERM
    printf '%s\n' "$$" > "$pid_file.$$"
    mv -f "$pid_file.$$" "$pid_file"

    while true; do
        ./gemini_v3 &
        wait "$!" || true
        printf '[%s] 监视器退出，两秒后重启\n' "$(date +%T)"
        sleep 2 &
        wait "$!" || true
    done
fi

# 所有启停请求使用同一把锁，监视器本身由独立进程运行。
if [[ ${1-} != --locked ]]; then
    exec /usr/bin/lockf -k "$state/control.lock" /bin/bash "$script" --locked "${1:-start}"
fi

supervisor_running() {
    [[ "$pid" =~ ^[1-9][0-9]+$ ]] &&
        [[ $(ps -ww -p "$pid" -o command= 2>/dev/null) == "/bin/bash $script --supervise" ]]
}

legacy_supervisors() {
    local candidate
    # 老脚本没有PID记录，只接受同一用户、同一个检出目录和已知启动命令。
    for candidate in $(pgrep -u "$UID" -f '(^|/)bash -c while true; do \./gemini_v3 >> gemini_v3\.log' || true); do
        if /usr/sbin/lsof -a -p "$candidate" -d cwd -Fn 2>/dev/null | grep -Fxq "n$PWD"; then
            printf '%s\n' "$candidate"
        fi
    done
}

stop_legacy() {
    local supervisor child
    for supervisor in $1; do
        # 先暂停旧监督进程，防止它在停止期间再生出一个监视器。
        if kill -STOP "$supervisor" 2>/dev/null; then
            for child in $(pgrep -P "$supervisor" -x gemini_v3 || true); do
                kill -TERM "$child" 2>/dev/null || true
            done
            kill -TERM "$supervisor" 2>/dev/null || true
            kill -CONT "$supervisor" 2>/dev/null || true
        fi
    done
}

pid=$(cat "$pid_file" 2>/dev/null || true)
legacy=$(legacy_supervisors)
case "${2-}" in
    start)
        if supervisor_running; then
            echo "监视器已运行，PID $pid"
            exit 0
        fi
        if [[ -n "$legacy" ]]; then
            echo "旧版监视器仍在运行。运行./stop.sh停止旧版后再启动新版。"
            exit 0
        fi
        rm -f "$pid_file"
        if [[ ! -x ./gemini_v3 || gemini_v3.swift -nt ./gemini_v3 ||
              app-src/ApproverCore.swift -nt ./gemini_v3 ]]; then
            ./build.sh
        fi
        nohup /bin/bash "$script" --supervise </dev/null >>"$log" 2>&1 &
        new_pid=$!
        for ((attempt = 0; attempt < 50; attempt++)); do
            pid=$(cat "$pid_file" 2>/dev/null || true)
            if [[ "$pid" == "$new_pid" ]] && supervisor_running; then
                echo "已启动监视器，日志 $log"
                exit 0
            fi
            kill -0 "$new_pid" 2>/dev/null || break
            sleep 0.1
        done
        echo "监视器启动失败，查看 $log" >&2
        exit 1
        ;;
    stop)
        if supervisor_running; then
            kill -TERM "$pid"
        elif [[ -z "$legacy" ]]; then
            rm -f "$pid_file"
            echo "监视器未运行"
            exit 0
        fi
        stop_legacy "$legacy"
        for ((attempt = 0; attempt < 50; attempt++)); do
            if ! supervisor_running && [[ -z $(legacy_supervisors) ]]; then
                echo "已停止监视器"
                exit 0
            fi
            sleep 0.1
        done
        echo "监视器未在五秒内退出，查看 $log" >&2
        exit 1
        ;;
    *)
        echo "请使用 ./start.sh 或 ./stop.sh" >&2
        exit 2
        ;;
esac
