# Gemini 批准助手 (Gemini Approver)

macOS 原生轻量级小工具，配合 macOS 版 Gemini（`com.google.GeminiMacOS`）使用，提供前台与后台对话的自动确认、防自动锁屏与顶部菜单栏快捷控制。纯本地运行，不联网、不收集任何数据。

## 界面预览

| 主窗口 · 浅色运行态 | 主窗口 · 深色运行态 |
| :---: | :---: |
| ![主窗口浅色模式](docs/screenshots/main-light.png) | ![主窗口深色模式](docs/screenshots/main-dark.png) |

| 菜单栏常驻快捷浮窗 | 首次运行 · 权限引导 |
| :---: | :---: |
| ![菜单栏快捷浮窗](docs/screenshots/menubar-popover.png) | ![辅助功能授权引导](docs/screenshots/permission-guide.png) |

## 核心功能

- **前台自动确认**：检测到当前窗口中的「允许」按钮时自动触发点击（通常 1–3 秒内响应）。
- **后台对话切换处理**：读取侧栏会话状态，当后台对话出现「需要注意 / 等待 / 输入」提示时，自动切换过去处理并切回原对话；可在界面中随时单独关闭此开关。
- **监视期间防自动锁屏**：开启监视时自动持有 `IOPMAssertionTypePreventUserIdleDisplaySleep` 电源断言，防止闲置自动锁屏导致辅助功能暂停；暂停或退出后立即释放。
- **顶部菜单栏常驻**：关闭主窗口后自动驻留顶部菜单栏，图标实时反馈运行状态，点击浮窗可一键暂停/继续、开关防锁屏或重新打开主窗口。
- **精确计数与结构化日志**：仅在 `AXPress` 实际成功时累加次数（右键「已批准」卡片可重置），实时日志按前台、后台、系统事件分色展示，并同步写入 `~/gemini-approver/app.log`。

## 安装与使用

### 1. 下载安装

在本仓库 **Releases** 页面下载最新 `.dmg` 安装包，将 `Gemini批准助手.app` 拖入 `Applications` 文件夹。

### 2. 首次打开

本应用使用个人自签名证书打包，首次打开时：
- 在「应用程序」中右键点击 `Gemini批准助手.app` → 选择「打开」→ 在弹窗中点击「打开」。
- 也可在「系统设置 → 隐私与安全性」底部点击「仍要打开」。

### 3. 授予辅助功能权限

首次运行后，窗口顶部会显示橙色引导横幅：
1. 点击「打开授权设置」（或前往「系统设置 → 隐私与安全性 → 辅助功能」）。
2. 打开「Gemini批准助手」开关。
3. 回到窗口，状态显示「已授权」后点击「开始」（或直接按 `Return` 键）。

## v1.3 新增：命令文件中继

Gemini 沙箱执行不了的本机命令（git push、签名、写 ~/Applications 等），
可通过 `~/gemini-bridge/inbox` 写 JSON 请求由本机代办，结果写回 outbox。
协议详见 [BRIDGE.md](BRIDGE.md)，App 内有一键复制协议说明的按钮。

## 原理与使用边界

- **基于 macOS Accessibility API（`AXUIElement`）**：通过系统无障碍接口识别「允许」按钮并执行 `AXPress`，不联网、不上传数据。
- **视口剪枝优化**：遍历时跳过 `AXStaticText` / `AXImage` 子树，前台通道仅扫描与窗口可视区域相交的节点，降低无障碍树访问开销。
- **锁屏说明**：macOS 在锁屏或合盖睡眠后会暂停一切辅助功能读取与操作。开启「监视时阻止屏幕自动锁屏」可避免闲置锁屏，但手动锁屏（`Ctrl + Cmd + Q`）或合盖后仍无法工作。

## 从源码构建

零第三方依赖，只需要 macOS 12+ 与 Xcode Command Line Tools（`swiftc`）：

```bash
./build-dmg.sh
```

> 提示：`build-dmg.sh` 默认使用本机钥匙串中的自签名证书 `GeminiApprover Code Signing` 签名，以便升级后保持辅助功能授权不失效；在其他机器构建时可替换为自己的证书。

## 仓库内容

| 路径 | 说明 |
| --- | --- |
| `app-src/GeminiApprover.swift` | macOS SwiftUI 图形界面 App 完整源码（单文件） |
| `build-dmg.sh` | 编译、签名、安装至 `~/Applications` 并打包 `.dmg` |
| `docs/screenshots/` | README 展示用 Retina 界面截图 |
| `gemini_v3.swift` | 无界面命令行版监视器（调试/终端使用） |
| `start.sh` / `stop.sh` / `build.sh` | 命令行版启停与构建脚本 |

## 更新日志

### v1.2
- **修复双倍计数问题**：改用 `AXPress` 成功回调精确计数，解决此前后台处理因日志双关键词命中导致计数翻倍的问题。
- **全新原生 macOS 界面**：重构为卡片式布局（状态主卡片、三格指标栏、原生 Switch 分组设置、语义分色实时日志，适配浅色/深色模式）。
- **新增菜单栏常驻浮窗**：关闭主窗口后自动驻留顶部菜单栏，支持快捷操作。
- **新增「后台对话自动切换批准」独立开关**：可按需开关后台会话自动切换。

### v1.1
- 新增监视期间阻止屏幕自动锁屏（`IOPMAssertionTypePreventUserIdleDisplaySleep`），暂停或退出自动释放。
- 改用稳定自签名证书，重编译升级后辅助功能授权不失效。

### v1.0
- 首个图形界面版本，支持前后台自动确认、实时日志与 DMG 分发。
