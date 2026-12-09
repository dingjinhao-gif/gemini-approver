<p align="center">
  <img src="app-src/AppIcon.png" alt="Gemini 批准助手图标" width="112" />
</p>

<h1 align="center">Gemini 批准助手 (Gemini Approver)</h1>

<p align="center">
  <strong>macOS 原生轻量级工具 · 自动批准 Gemini.app 确认弹窗 + 本地终端命令文件中继</strong>
</p>

当你在 macOS 版 Gemini（`com.google.GeminiMacOS`）中并行跑多个自动化开发任务时，一方面频繁手动点击「允许」容易打断节奏，另一方面 Gemini 沙箱无法直接访问登录钥匙串、`~/Applications` 或执行 `codesign` / `git push`。

**Gemini 批准助手**集成了两个核心能力：
1. **自动批准**：基于 macOS 原生辅助功能（Accessibility）接口，静默完成前后台对话的自动确认。
2. **命令文件中继（v1.3+）**：监听 `~/gemini-bridge/inbox/`，把 Gemini 写入的本机命令任务在宿主环境代为执行并把结果写回 `outbox/`。

全程纯本地运行，不联网、不收集任何数据。

## 界面预览（v1.3.2）

| 主窗口 · 浅色运行态 | 主窗口 · 深色运行态 |
| :---: | :---: |
| ![主窗口浅色模式](docs/screenshots/main-light.png) | ![主窗口深色模式](docs/screenshots/main-dark.png) |

| 菜单栏常驻快捷浮窗 | 首次运行 · 权限引导 |
| :---: | :---: |
| ![菜单栏快捷浮窗](docs/screenshots/menubar-popover.png) | ![辅助功能授权引导](docs/screenshots/permission-guide.png) |

## 核心功能

- **前台秒级批准**：检测到当前窗口出现「允许」按钮时自动触发点击（通常 1–3 秒内响应）。
- **后台对话自动切换批准**：扫描侧栏会话状态，发现后台对话标记「需要注意 / 等待 / 输入」时自动切过去批准并切回原对话；不想被打断输入时可随时在界面单独关闭。
- **终端命令文件中继（v1.3+）**：
  - 独立开关控制，与「开始/暂停」自动批准解耦，App 启动即就绪；
  - 原子 claim 机制（先移入 `done/` 归档再执行，防止重复跑），每条任务独立线程并发执行；
  - 基于 `posix_spawn` + `POSIX_SPAWN_SETPGROUP` + `POSIX_SPAWN_CLOEXEC_DEFAULT`，并发管道互不阻塞，超时按进程组连根终止子进程树；
  - 界面内置「中继协议说明」一键复制按钮，直接粘贴到任意 Gemini 对话即可启用。
- **监视期间防自动锁屏**：开启监视时持有 `IOPMAssertionTypePreventUserIdleDisplaySleep` 电源断言，避免闲置锁屏导致辅助功能暂停；暂停或退出后立即释放。
- **顶部菜单栏常驻**：关闭主窗口不退出程序，顶部菜单栏图标实时指示状态，浮窗可一键暂停/继续、开关防锁屏与后台切换或唤起主窗口。
- **精确计数与语义分色日志**：仅在 `AXPress` 实际成功时累加次数（右键「已批准」卡片可重置），日志按前台（绿）、后台（蓝）、中继（紫）、警告（橙）、系统（灰）分色展示，并同步写入 `~/gemini-approver/app.log`。

## 终端命令文件中继速览

完整协议见 [BRIDGE.md](BRIDGE.md)。基本流转如下：

```text
Gemini 写请求 ──> ~/gemini-bridge/inbox/<名>.request.json ──> 批准助手 1.5s 内受理并归档至 done/
                                                              │
Gemini 轮询读取 <── ~/gemini-bridge/outbox/<名>.result.json <─┘
```

- 请求文件须先写同名 `.tmp` 再 `mv` 原子改名，包含 `cmd`（必填）、`cwd`（可选，默认用户主目录）、`timeout`（可选，默认 300s，上限 3600s）。
- 结果 JSON 返回 `exit_code`、`stdout`、`stderr`、`duration_sec`、`timed_out`（超长输出各截断保留末尾 64KB）。
- 启用方式：点击 App 界面中的「复制」按钮，把协议说明粘贴给 Gemini 对话或写入项目 `HANDOFF.md` / `AGENTS.md` 即可。

## 安装与首次使用

### 1. 下载安装

在本仓库 **Releases** 页面下载最新 `.dmg` 安装包（推荐带 ASCII 文件名的 `GeminiApprover-x.x.x.dmg`），将 `Gemini批准助手.app` 拖入 `Applications` 文件夹。

### 2. 首次打开

本应用使用个人自签名证书构建，未经过 Apple 公证：
- 在「应用程序」中右键点击 `Gemini批准助手.app` → 选择「打开」→ 在弹窗中点击「打开」。
- 也可在「系统设置 → 隐私与安全性」底部点击「仍要打开」。

### 3. 授予辅助功能权限

首次运行后，窗口顶部会弹出橙色引导横幅：
1. 点击「打开授权设置」（或前往「系统设置 → 隐私与安全性 → 辅助功能」）。
2. 打开「Gemini批准助手」的开关。
3. 回到窗口，状态栏变为「已授权」后即可点击「开始」（或直接按 `Return` 键）。

> 提示：仅使用「命令文件中继」功能不需要辅助功能权限，App 启动后中继即可独立工作。

## 原理与使用边界

- **基于 macOS Accessibility API（`AXUIElement`）**：通过系统无障碍接口识别「允许」按钮并执行 `AXPress`，不联网、不上传任何内容。
- **视口剪枝优化**：遍历时跳过 `AXStaticText` / `AXImage` 子树，前台通道仅扫描与窗口可视区域相交的节点，降低无障碍树访问开销。
- **锁屏说明**：macOS 在锁屏或合盖睡眠后会暂停一切辅助功能读取与操作。开启「监视时阻止屏幕自动锁屏」可避免闲置锁屏，但手动锁屏（`Ctrl + Cmd + Q`）或合盖后仍无法工作。

## 从源码自行构建

零第三方依赖，只需要 **macOS 12+** 与 **Xcode Command Line Tools（`swiftc`）**：

```bash
./build-dmg.sh
```

> 提示：`build-dmg.sh` 默认使用本机钥匙串中的自签名证书 `GeminiApprover Code Signing` 签名，以便重编译升级后辅助功能授权不失效；在其他机器构建时可替换为自己的证书。

## 仓库结构

| 路径 | 说明 |
| --- | --- |
| `app-src/GeminiApprover.swift` | macOS SwiftUI 图形界面 App 完整源码（含自动批准 + 命令中继，单文件） |
| `app-src/AppIcon.icns` / `AppIcon.png` | macOS 多分辨率应用图标与 1024px 源图 |
| `BRIDGE.md` | 终端命令文件中继协议完整规范 |
| `build-dmg.sh` | 一键编译、签名、安装至 `~/Applications` 并打包 `.dmg` |
| `docs/screenshots/` | README 展示用真实界面 Retina 截图 |
| `gemini_v3.swift` | 无界面命令行版监视器（调试/终端使用） |
| `start.sh` / `stop.sh` / `build.sh` | 命令行版启停与构建脚本 |

## 更新日志

### v1.3.2
- **中继超时连根终止进程组**：改用 `posix_spawn` + `POSIX_SPAWN_SETPGROUP`，超时按进程组 `kill(-pid, ...)` 清理完整子进程树，被信号终止时按 bash 惯例返回 `128 + sig`。
- **修复并发中继 fd 泄漏**：启用 `POSIX_SPAWN_CLOEXEC_DEFAULT` 防止并发子进程继承彼此管道写端，快命令不再被慢命令拖住 EOF。

### v1.3.1
- **修复中继开关重启问题**：修复关闭再重新打开「命令文件中继」开关后监听线程未恢复运行的 Bug。

### v1.3.0
- **新增终端命令文件中继**：支持 `~/gemini-bridge/inbox` → `outbox` 异步命令执行与 `done/` 审计归档，新增协议文档 [BRIDGE.md](BRIDGE.md) 与界面一键复制协议说明按钮。

### v1.2.1
- 新增自定义 macOS 应用图标（`AppIcon.icns`），窗口与浮窗版本号改为动态读取 Bundle 信息。

### v1.2
- **修复双倍计数问题**：改用 `AXPress` 成功回调精确计数，解决此前后台审批计数翻倍问题。
- **全新原生 macOS 界面与菜单栏常驻浮窗**：卡片式主窗口（浅/深色自适应）+ 顶部菜单栏快捷面板 +「后台对话自动切换批准」独立开关。

### v1.1
- 新增监视期间阻止屏幕自动锁屏（`IOPMAssertionTypePreventUserIdleDisplaySleep`），改用稳定自签名证书保持升级后授权不失效。

### v1.0
- 首个图形界面版本，支持前后台自动批准、实时日志与 DMG 打包分发。
