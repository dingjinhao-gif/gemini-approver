#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

source scripts/swift-sources.sh
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-watcher-test.XXXXXX")
checkout="$test_dir/fork with spaces"
mkdir "$checkout"
cp start.sh stop.sh "$checkout/"
mkdir "$checkout/scripts"
cp -p scripts/swift-sources.sh "$checkout/scripts/"
swiftc -O -parse-as-library "${watcher_sources[@]}" tests/watcher-fixture.swift \
    -o "$checkout/gemini_v3"
cd "$checkout"
cleanup() {
    ./stop.sh >/dev/null 2>&1 || true
    if [[ -x "$test_dir/other/stop.sh" ]]; then "$test_dir/other/stop.sh" >/dev/null 2>&1 || true; fi
    rm -rf -- "$test_dir"
}
trap cleanup EXIT

# 只启动测试进程，检查重启与停机，不接触辅助功能。
./stop.sh
./start.sh > "$test_dir/first" &
first=$!
./start.sh > "$test_dir/second" &
second=$!
wait "$first"
wait "$second"
grep -q '已启动监视器' "$test_dir/first" "$test_dir/second"
grep -q '监视器已运行' "$test_dir/first" "$test_dir/second"

for ((attempt = 0; attempt < 50; attempt++)); do
    [[ ! -s fake-pids ]] || break
    sleep 0.1
done
test "$(wc -l < fake-pids | tr -d ' ')" = 1
test ! -e background
test "$(stat -f %Lp .gemini_v3-state)" = 700
test "$(stat -f %Lp gemini_v3.log)" = 600
mkdir "$test_dir/other"
cp start.sh stop.sh gemini_v3 "$test_dir/other/"
mkdir "$test_dir/other/scripts"
cp -p scripts/swift-sources.sh "$test_dir/other/scripts/"
if "$test_dir/other/start.sh" >"$test_dir/conflict" 2>&1; then
    echo "不同检出目录重复启动成功" >&2
    exit 1
fi
grep -q '另一实例正在自动审批' "$test_dir/conflict"
child=$(tail -n 1 fake-pids)
kill -TERM "$child"
for ((attempt = 0; attempt < 50; attempt++)); do
    [[ $(tail -n 1 fake-pids) == "$child" ]] || break
    sleep 0.1
done
test "$(wc -l < fake-pids | tr -d ' ')" = 2
child=$(tail -n 1 fake-pids)
./stop.sh
if kill -0 "$child" 2>/dev/null; then
    echo "停止监视器后，子进程仍在运行" >&2
    exit 1
fi
test ! -e .gemini_v3-state/monitor.pid
./stop.sh

# 强制终止监督进程。子进程应主动退出，不依赖随后执行的stop.sh。
./start.sh --background
test -f background
child=$(tail -n 1 fake-pids)
kill -KILL "$(cat .gemini_v3-state/monitor.pid)"
for ((attempt = 0; attempt < 50; attempt++)); do
    kill -0 "$child" 2>/dev/null || break
    sleep 0.1
done
if kill -0 "$child" 2>/dev/null; then
    echo "监督进程失联后监视器仍在运行" >&2
    exit 1
fi
./stop.sh

# 子进程未就绪就退出，启动必须失败且不能进入重试循环。
rm fake-pids
touch fail-startup
if ./start.sh; then echo "监视器未就绪仍报告成功" >&2; exit 1; fi
test ! -e .gemini_v3-state/monitor.pid
test "$(wc -l < fake-pids | tr -d ' ')" = 1
rm fail-startup fake-pids

# 撤权后不应自行恢复。意外崩溃有三次按指数退避的重试机会。
./start.sh
touch revoked
for ((attempt = 0; attempt < 50; attempt++)); do
    [[ -e .gemini_v3-state/monitor.pid ]] || break
    sleep 0.1
done
test ! -e .gemini_v3-state/monitor.pid
test "$(wc -l < fake-pids | tr -d ' ')" = 1
rm revoked fake-pids
./start.sh
touch crash
for ((attempt = 0; attempt < 150; attempt++)); do
    [[ -e .gemini_v3-state/monitor.pid ]] || break
    sleep 0.1
done
test ! -e .gemini_v3-state/monitor.pid
test "$(wc -l < fake-pids | tr -d ' ')" = 4
grep -q '已停止自动重启' gemini_v3.log
rm crash

# 新脚本能识别并停掉同一检出目录里仍在运行的旧监督进程。
rm fake-pids
/bin/bash -c 'while true; do ./gemini_v3 >> gemini_v3.log 2>&1; echo watcher-died >> gemini_v3.log; sleep 2; done' &
legacy_pid=$!
for ((attempt = 0; attempt < 50; attempt++)); do
    [[ ! -s fake-pids ]] || break
    sleep 0.1
done
./start.sh | grep -q '旧版监视器仍在运行'
test "$(wc -l < fake-pids | tr -d ' ')" = 1
child=$(tail -n 1 fake-pids)
./stop.sh
wait "$legacy_pid" 2>/dev/null || true
for ((attempt = 0; attempt < 50; attempt++)); do
    kill -0 "$child" 2>/dev/null || break
    sleep 0.1
done
if kill -0 "$child" 2>/dev/null; then
    echo "停止旧监督进程后，旧监视器仍在运行" >&2
    exit 1
fi

# 编译失败时不得启动会不断重试的监视进程。
rm gemini_v3
printf '#!/bin/bash\nexit 7\n' > build.sh
chmod +x build.sh
if ./start.sh; then
    echo "编译失败后启动脚本仍报告成功" >&2
    exit 1
fi
test ! -e .gemini_v3-state/monitor.pid
echo "命令行监视器测试通过"
