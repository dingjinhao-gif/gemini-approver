#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")"

script="$PWD/start.sh"
state="$PWD/.gemini_v3-state"
pid_file="$state/monitor.pid"
worker_file="$state/worker.pid"
ready_file="$state/worker.ready"
log="$PWD/gemini_v3.log"
umask 077
if [[ -L "$state" || ( -e "$state" && ( ! -d "$state" || ! -O "$state" ) ) ]]; then
    echo "无法确认监视器状态目录，已保留原路径 $state" >&2
    exit 1
fi
mkdir -p "$state"
chmod 700 "$state"

read_pid() {
    cat "$1" 2>/dev/null || true
}

if [[ ${1-} == --supervise ]]; then
    shift
    exit_supervisor() {
        local child
        for child in $(jobs -p); do
            kill "$child" 2>/dev/null || true
            wait "$child" 2>/dev/null || true
        done
        if [[ $(read_pid "$pid_file") == "$$" ]]; then
            rm -f "$pid_file" "$ready_file" "$worker_file"
        fi
    }
    trap exit_supervisor EXIT
    trap 'exit 0' INT TERM
    printf '%s\n' "$$" > "$pid_file.$$"
    mv -f "$pid_file.$$" "$pid_file"

    failures=0
    while true; do
        rm -f "$ready_file"
        started=$SECONDS
        ./gemini_v3 --supervised "$$" "$@" &
        worker=$!
        printf '%s\n' "$worker" > "$worker_file"
        status=0
        wait "$worker" || status=$?
        if [[ $(read_pid "$ready_file") != "$worker" || $status == 77 || $status == 75 ]]; then
            echo "监视器未就绪、权限已撤销或运行条件不满足，停止重试（退出码 ${status}）"
            exit 1
        fi
        rm -f "$ready_file" "$worker_file"
        if (( SECONDS - started >= 60 )); then failures=0; fi
        failures=$((failures + 1))
        if (( failures > 3 )); then
            echo "监视器连续异常退出，已停止自动重启。请检查日志后手动启动。"
            exit 1
        fi
        delay=$((1 << (failures - 1)))
        printf '[%s] 监视器退出（退出码 %s），%s秒后重试（%s/3）\n' "$(date +%T)" "$status" "$delay" "$failures"
        sleep "$delay" &
        wait "$!" || true
    done
fi

# 只串行化本目录的启停。跨目录及图形版互斥由真正执行审批的子进程负责。
if [[ ${1-} != --locked ]]; then
    case "$*" in
        ""|--background) action=start ;;
        stop) action=stop; shift ;;
        *) echo "用法：./start.sh [--background] 或 ./stop.sh" >&2; exit 2 ;;
    esac
    exec /usr/bin/lockf -k "$state/control.lock" /bin/bash "$script" --locked "$action" "$@"
fi

supervisor_running() {
    local command
    [[ "$pid" =~ ^[1-9][0-9]+$ ]] || return 1
    command=$(ps -ww -p "$pid" -o command= 2>/dev/null) || return 1
    [[ "$command" == "/bin/bash $script --supervise" || "$command" == "/bin/bash $script --supervise --background" ]]
}

worker_running() {
    local command
    [[ "$pid" =~ ^[1-9][0-9]+$ && "$worker" =~ ^[1-9][0-9]+$ ]] || return 1
    command=$(ps -ww -p "$worker" -o command= 2>/dev/null) || return 1
    [[ "$command" == "./gemini_v3 --supervised $pid" || "$command" == "./gemini_v3 --supervised $pid --background" ]] &&
        /usr/sbin/lsof -a -p "$worker" -d cwd -Fn 2>/dev/null | grep -Fxq "n$PWD"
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

pid=$(read_pid "$pid_file")
worker=$(read_pid "$worker_file")
legacy=$(legacy_supervisors)
case "${2-}" in
    start)
        shift 2
        if supervisor_running; then
            if [[ $(read_pid "$ready_file") == "$worker" ]] && worker_running; then
                echo "监视器已运行，PID ${worker}。修改模式请先运行./stop.sh"
                exit 0
            fi
            echo "监督进程仍在运行，监视器尚未就绪，请检查 $log 或运行./stop.sh" >&2
            exit 1
        fi
        if worker_running; then
            echo "上次启动的监视器仍在退出，请先运行./stop.sh" >&2
            exit 1
        fi
        if [[ -n "$legacy" ]]; then
            echo "旧版监视器仍在运行。运行./stop.sh停止旧版后再启动新版。"
            exit 0
        fi
        rm -f "$pid_file" "$worker_file" "$ready_file"
        if [[ ! -x ./gemini_v3 || gemini_v3.swift -nt ./gemini_v3 ||
              app-src/ApproverCore.swift -nt ./gemini_v3 || app-src/ProcessLease.swift -nt ./gemini_v3 ||
              app-src/WatcherSession.swift -nt ./gemini_v3 ]]; then
            ./build.sh
        fi
        if [[ -L "$log" || ( -e "$log" && ( ! -f "$log" || ! -O "$log" ) ) ]]; then
            echo "无法确认日志文件，已保留原路径 $log" >&2
            exit 1
        fi
        if [[ -f "$log" ]]; then
            [[ $(stat -f %l "$log") == 1 ]] || { echo "日志文件存在其他硬链接，请先检查 $log" >&2; exit 1; }
            chmod 600 "$log"
        fi
        nohup /bin/bash "$script" --supervise "$@" </dev/null >>"$log" 2>&1 &
        pid=$!
        for ((attempt = 0; attempt < 50; attempt++)); do
            worker=$(read_pid "$worker_file")
            if [[ -n "$worker" && $(read_pid "$ready_file") == "$worker" ]] &&
                supervisor_running && worker_running; then
                echo "已启动监视器，日志 $log"
                exit 0
            fi
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.1
        done
        # 超时后的进程不能继续等待授权，也不能在后台悄悄开始审批。
        if supervisor_running; then kill -TERM "$pid" 2>/dev/null || true; fi
        if worker_running; then kill -TERM "$worker" 2>/dev/null || true; fi
        echo "监视器启动失败，请查看 $log" >&2
        tail -n 2 "$log" >&2
        exit 1
        ;;
    stop)
        if supervisor_running; then
            kill -TERM "$pid" 2>/dev/null || true
        elif worker_running; then
            kill -TERM "$worker" 2>/dev/null || true
        elif [[ -z "$legacy" ]]; then
            rm -f "$pid_file" "$worker_file" "$ready_file"
            echo "监视器未运行"
            exit 0
        fi
        stop_legacy "$legacy"
        for ((attempt = 0; attempt < 50; attempt++)); do
            if ! supervisor_running && ! worker_running && [[ -z $(legacy_supervisors) ]]; then
                rm -f "$pid_file" "$worker_file" "$ready_file"
                echo "已停止监视器"
                exit 0
            fi
            sleep 0.1
        done
        echo "监视器未在五秒内退出，查看 $log" >&2
        exit 1
        ;;
    *)
        echo "请使用 ./start.sh [--background] 或 ./stop.sh" >&2
        exit 2
        ;;
esac
