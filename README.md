# Gemini 批准助手 (Gemini Approver)

自动批准 macOS Gemini 应用（com.google.GeminiMacOS）中的命令执行审批。

- 前台对话出现「允许」按钮时自动点击
- 后台对话被标记「需要注意」时，自动切换过去批准再切回
- 界面上「开始 / 暂停」自行控制，实时日志和已批准计数

## 原理

通过 macOS 辅助功能（Accessibility）API 读取 Gemini 窗口的无障碍树，
识别描述为「允许，键盘快捷键为 Command Return」的按钮并执行 AXPress；
通过侧栏对话项的状态文本（进行中 / 需要注意）决定是否需要切换对话。
不联网、不注入 Gemini 进程、不收集任何数据。

## 安装

下载 Release 里的 `GeminiApprover-1.0.dmg`，拖入 Applications。

首次打开会被 Gatekeeper 拦截（未公证）：右键 → 打开。
若提示"已损坏"：`xattr -cr /Applications/Gemini批准助手.app`

首次运行需在系统设置中授予辅助功能权限（App 内有引导按钮）。

## 仓库内容

- `app-src/GeminiApprover.swift` — SwiftUI 图形界面 App 完整源码（单文件）
- `gemini_v3.swift` — 命令行版监视器（无界面，终端使用）
- `start.sh` / `stop.sh` / `build.sh` — 命令行版控制脚本
- `build-dmg.sh` — 从源码重新编译并打包 dmg

## 自行构建

```bash
./build-dmg.sh   # 产出 GeminiApprover-1.0.dmg，同时安装到 ~/Applications
```

无第三方依赖，只需要 macOS 12+ 和 Xcode 命令行工具（swiftc）。
