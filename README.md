<p align="center">
  <img src="app-src/AppIcon.png" alt="GeminiApprover图标" width="112" />
</p>

<h1 align="center">GeminiApprover</h1>

<p align="center">
  <strong>macOS 原生轻量级工具 · 自动批准 Gemini.app 确认弹窗 + 本地命令中继 + axtool UI 自动化</strong>
</p>

当你在 macOS 版 Gemini（`com.google.GeminiMacOS`）中并行跑多个自动化开发任务时，常见三个痛点：频繁手点「允许」打断节奏、沙箱无法执行受限本机命令（钥匙串/`git push`/`codesign`/超大目录）、以及纯终端够不着云端或桌面 App 的界面按钮。

**GeminiApprover**是一款原生macOS工具，提供三项功能。

1. **自动批准**：基于 macOS 辅助功能（Accessibility）接口，静默完成前后台对话的自动确认。
2. **终端命令文件中继（v1.3+）**：监听 `~/gemini-bridge/inbox/`，把 Gemini 写入的本机命令在宿主环境代为执行并把结果写回 `outbox/`。
3. **UI 自动化扩展 `axtool`（v1.5+）**：中继子进程自动继承宿主 App 的辅助功能授权，配合 `axtool` 可扫描并操控任意 macOS App 界面，结合 `screencapture` 实现视觉闭环。

全程纯本地运行，不联网、不收集任何数据。

## 界面预览

| 主窗口 · 浅色运行态 | 主窗口 · 深色运行态 |
| :---: | :---: |
| ![主窗口浅色模式](docs/screenshots/main-light.png) | ![主窗口深色模式](docs/screenshots/main-dark.png) |

| 菜单栏全功能快捷浮窗 | 首次运行 · 权限引导 |
| :---: | :---: |
| ![菜单栏快捷浮窗](docs/screenshots/menubar-popover.png) | ![辅助功能授权引导](docs/screenshots/permission-guide.png) |

## 核心功能

- **前台秒级批准**：检测到当前窗口出现「允许」按钮时自动触发点击（通常 1–3 秒内响应）。
- **后台对话自动切换批准**：扫描侧栏会话状态，发现后台对话标记「需要注意 / 等待 / 输入」时自动切过去批准并切回原对话；不想被打断输入时可随时在界面单独关闭。
- **终端命令文件中继（v1.3+）**：
  - 独立开关控制，与「开始/暂停」自动批准解耦，App 启动即就绪；
  - 原子 claim 机制（先移入 `done/` 归档再执行，防止重复跑），每条任务独立线程并发执行；
  - 基于 `posix_spawn` + `POSIX_SPAWN_SETPGROUP` + `POSIX_SPAWN_CLOEXEC_DEFAULT`，并发管道互不阻塞，超时按进程组连根终止子进程树；
  - 主窗口与菜单栏浮窗均内置「复制中继协议说明」按钮，一键粘贴给 Gemini 对话即可启用（与 [BRIDGE.md](BRIDGE.md) 同步）。
- **UI 自动化工具 `axtool`（v1.5.0）**：
  - 中继执行命令作为批准助手子进程，天然继承 macOS 辅助功能授权（`AXIsProcessTrusted = true`）；
  - 支持 `scan` / `click` / `clickxy` / `hover` / `type` / `key` / `drag`，其中`click`优先使用`AXPress`，坐标回退前会核实目标应用、窗口和元素。
  - 配合 `screencapture -x` 截屏与 `pbpaste`/`pbcopy` 剪贴板，可完成“扫描元素 → 悬停/点击 → 截屏确认”的完整 UI 自动化闭环。
- **菜单栏全功能浮窗 + 可隐藏 Dock 图标（v1.4.0）**：
  - App启动后驻留在顶部菜单栏。点击盾牌图标可查看浮窗，选择「打开主窗口」可查看设置和日志。关闭主窗口后，App仍在运行；
  - 支持关闭「在 Dock 中显示图标」（切换为 `.accessory` 纯菜单栏模式），随时可通过菜单栏图标或从启动台/访达再次点击 App 唤回主窗口。
- **监视期间防自动锁屏**：开启监视时持有 `IOPMAssertionTypePreventUserIdleDisplaySleep` 电源断言，避免闲置锁屏导致辅助功能暂停；暂停或退出后立即释放。
- **精确计数与语义分色日志**：仅在 `AXPress` 实际成功时累加次数，日志按前台（绿）、后台（蓝）、中继（紫）、警告（橙）、系统（灰）分色展示，并同步写入 `~/gemini-approver/app.log`。

## 终端命令中继与 `axtool` 速览

完整协议见 [BRIDGE.md](BRIDGE.md)。命令中继流转如下：

```text
Gemini 写请求 ──> ~/gemini-bridge/inbox/<名>.request.json ──> 批准助手 1.5s 内受理并归档至 done/
                                                              │
Gemini 轮询读取 <── ~/gemini-bridge/outbox/<名>.result.json <─┘
```

- 请求文件须先写同名 `.tmp` 再 `mv` 原子改名，包含 `cmd`（必填）、`cwd`（可选，默认用户主目录）、`timeout`（可选，默认 300s，上限 3600s）。
- 结果 JSON 返回 `exit_code`、`stdout`、`stderr`、`duration_sec`、`timed_out`（超长输出各截断保留末尾 64KB）。
- **`axtool` 常用子命令**（源码 `app-src/axtool.swift`，执行 `./build-dmg.sh` 自动编译到 `bin/axtool`）：

| 命令 | 用途 |
| --- | --- |
| `axtool scan --bundle <bundleId> [--depth N] [--all] [--output PATH]` | 输出界面元素JSON。`--all`包含静态文本与图片，`--output PATH`将完整结果保存到指定文件 |
| `axtool click --bundle <bundleId> --match "文字" [--index N] [--exact]` | 点击匹配项，索引从0开始。坐标回退前会核实目标 |
| `axtool clickxy <x> <y>` / `axtool hover <x> <y>` | 坐标点击 / 鼠标悬停（触发悬停态按钮如下载图标） |
| `axtool type "文本"` / `axtool key <键名> [--cmd] [--shift]` | Unicode 逐字符输入 / 特殊键与组合快捷键 |
| `axtool drag <x1> <y1> <x2> <y2>` | 拖拽操作 |

## 安装与首次使用

### 1. 下载安装

从本仓库的Releases页面下载安装包。打开`GeminiApprover-x.x.x.dmg`，将`GeminiApprover.app`拖入`Applications`文件夹。此前发布的安装包内可能仍使用`Gemini批准助手.app`。升级时先退出旧版，确认新版可用后再移除旧App。

`axtool`随DMG提供，位于App包内的`Contents/MacOS/axtool`。从源码构建也会生成`bin/axtool`。

### 2. 首次打开

本应用使用个人自签名证书构建，未经过 Apple 公证：
- 在「应用程序」中右键点击 `GeminiApprover.app` → 选择「打开」→ 在弹窗中点击「打开」。
- 也可在「系统设置 → 隐私与安全性」底部点击「仍要打开」。

### 3. 授予系统权限

- **辅助功能（自动批准 + `axtool` 必需）**：首次运行后点击菜单栏的盾牌图标，再点「打开授权设置」。在「系统设置 → 隐私与安全性 → 辅助功能」中打开「GeminiApprover」。
- **完全磁盘访问（可选，推荐开启中继时授予）**：在「隐私与安全性 → 完全磁盘访问权限」勾选「GeminiApprover」，避免中继访问桌面/文稿/下载等受保护目录时静默挂起等待系统弹窗而超时。
- **屏幕录制（可选，使用 `screencapture` 视觉确认时授予）**：在「隐私与安全性 → 录屏与系统录音」勾选「GeminiApprover」。

> 提示：在带刘海的 MacBook Pro 上，若顶部菜单栏图标过多，系统可能会把多余图标挤到刘海遮挡区域；按住 `Cmd` 拖动图标到右侧可见区即可正常显示。

## 原理与使用边界

- **基于 macOS Accessibility API（`AXUIElement`）**：通过系统无障碍接口识别「允许」按钮并执行 `AXPress`，不联网、不上传任何内容。
- **视口剪枝优化**：遍历时跳过 `AXStaticText` / `AXImage` 子树，前台通道仅扫描与窗口可视区域相交的节点，降低无障碍树访问开销。
- **锁屏说明**：macOS 在锁屏或合盖睡眠后会暂停一切辅助功能读取与操作。开启「监视时阻止屏幕自动锁屏」可避免闲置锁屏，但手动锁屏（`Ctrl + Cmd + Q`）或合盖后仍无法工作。
- **权限边界**：中继以当前用户完整权限执行命令，但不支持交互式 `sudo` 密码输入、钥匙串逐项授权弹窗及生物识别/Apple ID 确认。

## 从源码自行构建

零第三方依赖，只需要 **macOS 12+** 与 **Xcode Command Line Tools（`swiftc`）**：

```bash
./build-dmg.sh
```

脚本在临时目录构建同时支持 Apple Silicon 和 Intel 的 `GeminiApprover.app` 及 `axtool`，校验签名和 DMG 后写出 `GeminiApprover-x.x.x.dmg`，再原子替换安装到 `~/Applications/GeminiApprover.app`。`--no-install` 可以只构建产物。

默认签名身份为`GeminiApprover Code Signing`。可通过`GEMINI_APPROVER_SIGN_IDENTITY`指定证书，或使用临时签名运行本地验证。

```bash
output=$(mktemp -d)
GEMINI_APPROVER_SIGN_IDENTITY=- GEMINI_APPROVER_OUTPUT_DIR="$output" ./build-dmg.sh --no-install
bash tests/verify-package.sh "$output"/*.dmg
```

`GEMINI_APPROVER_OUTPUT_DIR`指定产物目录，`GEMINI_APPROVER_INSTALL_DIR`指定安装目录。GitHub Actions使用相同的命令验证通用DMG、最低系统版本和签名，并运行`tests/check-*.sh`中的回归测试。

## 仓库结构

| 路径 | 说明 |
| --- | --- |
| `app-src/GeminiApprover.swift` | macOS SwiftUI 主窗口、菜单栏与状态管理入口 |
| `app-src/ApproverCore.swift` | GUI 与 CLI 共用的自动审批核心引擎 |
| `app-src/BridgeWatcher.swift` | 命令文件中继引擎（进程组超时管理、结果暂存与重启恢复） |
| `app-src/MenuBarPanel.swift` | 多屏/边缘自适应定位与圆角蒙版浮窗面板 |
| `app-src/FileLog.swift` | 线程安全并发日志写入器 |
| `app-src/axtool.swift` | macOS UI 自动化命令行工具源码（构建输出至 `bin/axtool` 及 App 包内） |
| `app-src/AppIcon.icns` / `AppIcon.png` | macOS 多分辨率应用图标与 1024px 源图 |
| `BRIDGE.md` | 终端命令中继 + `axtool` UI 自动化协议完整规范 |
| `build-dmg.sh` | 通用二进制编译（arm64 + x86_64）、签名、校验、打包 DMG 并原子安装 |
| `tests/` | 自动审批、中继、axtool、日志、浮窗、CLI 及 DMG 打包全套回归测试 |
| `docs/screenshots/` | README 展示用真实界面 Retina 截图 |
| `gemini_v3.swift` | 无界面命令行版监视器（调试/终端使用） |
| `start.sh` / `stop.sh` / `build.sh` | 命令行版启停与构建脚本 |

## 更新日志

### v1.6.1
- **优化菜单栏与主窗口监视体验（#9）**：统一主窗口与菜单栏的 5 种监视状态（等待授权 / 已暂停 / 等待 Gemini 启动 / 等待对话窗口 / 正在监视）；精简菜单栏浮窗布局并放大盾牌图标；启动默认驻留菜单栏、按需打开主窗口；新增窗口先定尺寸再定位与多屏位置记忆。
- **美化 DMG 拖拽安装界面（#10）**：为 DMG 的 Finder 窗口加入 Retina 浅蓝紫拖拽背景与自定义布局，给 `使用说明.txt` 设置小号自定义文档图标，并扩展 `tests/verify-package.sh` 校验 Finder 资源。

### v1.6.0
- **统一英文应用与安装包命名（#1）**：应用包统一为 `GeminiApprover.app`，安装包统一为 `GeminiApprover-<版本号>.dmg`。
- **通用二进制打包与 CI 验证（#8）**：支持 Apple Silicon（`arm64`）+ Intel（`x86_64`）通用二进制，固定 macOS 12.0 部署目标，内置 `axtool` 至 App 包与 DMG，支持原子替换安装、`--no-install` 与 GitHub Actions 自动回归。
- **模块化重构与稳定性全面升级（#2–#7）**：
  - 拆出 `ApproverCore.swift`（GUI/CLI 共用核心，暂停/关闭后台切换立即取消旧轮次并校验目标会话）；
  - 拆出 `BridgeWatcher.swift`（唯一请求 ID 防重、输出按字节保留、结果暂存重试与重启中断恢复，并兼容 Swift 5.8）；
  - 拆出 `MenuBarPanel.swift`（修复多屏/边缘浮窗定位与毛玻璃圆角残影）与 `FileLog.swift`（自动建目录与并发安全写入）；
  - 修复 `axtool` 元素匹配、坐标回退核验、系统 JSON 编码与 `scan --output PATH`；
  - 修复命令行监视器 `start.sh` / `stop.sh` 进程锁与重启守护。

### v1.5.0
- **新增 `axtool` UI 自动化体系**：中继子进程自动继承宿主 App 辅助功能授权，新增 `app-src/axtool.swift`（支持 `scan` / `click` / `clickxy` / `hover` / `type` / `key` / `drag`，`click` 优先 `AXPress` 不抢焦点），并纳入 `build-dmg.sh` 自动编译。
- **协议文档全量同步**：App 内「复制中继协议说明」与 [BRIDGE.md](BRIDGE.md) 同步补充 `axtool`、`screencapture` 截屏与剪贴板规范。

### v1.4.0
- **菜单栏浮窗功能与主窗口全面对齐**：浮窗新增计数重置、未授权提醒、命令文件中继与 Dock 图标开关、复制中继协议说明以及日志文件/清空日志操作。
- **新增「在 Dock 中显示图标」开关**：关闭后切换为纯菜单栏常驻模式（`.accessory`），状态持久化保存。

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
