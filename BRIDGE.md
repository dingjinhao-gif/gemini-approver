# 终端命令文件中继协议（v1.3.0 起）

Gemini 沙箱无法执行的命令（钥匙串、`~/Applications`、系统签名、`git push` 等受限操作），
通过文件中继由本机「Gemini批准助手」代为执行，**无黑名单，命令按原样执行**。

## 流程

```
Gemini 写请求 ──> ~/gemini-bridge/inbox/<名>.request.json ──> 批准助手 1.5s 内受理
                                                              │
Gemini 轮询读取 <── ~/gemini-bridge/outbox/<名>.result.json <─┘
```

## 请求格式

文件名：`<对话标识>-<三位递增序号>.request.json`（如 `qishui-001.request.json`）。
**必须先写 `.tmp` 再 mv 改名**（原子写入，防止读到半截文件）：

```bash
cat > ~/gemini-bridge/inbox/qishui-001.request.json.tmp <<'JSON'
{"cmd": "cd ~/gemini-approver && ./build-dmg.sh && git push origin main",
 "cwd": "/Users/dingjinhao", "timeout": 600}
JSON
mv ~/gemini-bridge/inbox/qishui-001.request.json.tmp ~/gemini-bridge/inbox/qishui-001.request.json
```

字段：
- `cmd`（必填）：完整 shell 命令，可用 `&&`/`;` 串联
- `cwd`（可选）：工作目录，默认用户主目录
- `timeout`（可选）：秒，默认 300，最大 3600；超时先 SIGTERM 再 SIGKILL

## 结果格式 `outbox/<同名>.result.json`

```json
{
  "exit_code": 0,
  "stdout": "……",
  "stderr": "……",
  "duration_sec": 12.3,
  "timed_out": false
}
```

stdout/stderr 超长时各保留**末尾** 64KB 并标注截断。
受理后请求文件移入 `~/gemini-bridge/done/` 归档（审计用）。

## 给 Gemini 会话的配置方式

把本文件内容（或 App 里「中继协议说明」一键复制的文本）粘贴到对话中，
或写入项目的 HANDOFF/AGENTS 文档，Gemini 读到即会使用。
