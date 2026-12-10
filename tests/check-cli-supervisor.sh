#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/gemini-watcher-test.XXXXXX")
checkout="$test_dir/fork with spaces"
mkdir "$checkout"
cp start.sh stop.sh "$checkout/"
cd "$checkout"
cleanup() {
    ./stop.sh >/dev/null 2>&1 || true
    rm -rf -- "$test_dir"
}
trap cleanup EXIT

# 只启动测试进程，检查重启与停机，不接触辅助功能。
cat <<'FAKE' | xcrun clang -x c - -o gemini_v3
#include <stdio.h>
#include <unistd.h>

int main(void) {
    FILE *log = fopen("fake-pids", "a");
    if (log == NULL) return 1;
    fprintf(log, "%d\n", getpid());
    fclose(log);
    sleep(60);
    return 0;
}
FAKE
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
