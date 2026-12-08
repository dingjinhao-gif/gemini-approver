# Gemini 批准助手 — 交接文档

最后更新：2026-12-08（v1.2）

## 这是什么

macOS 菜单级小工具：监视 Gemini.app（bundle id `com.google.GeminiMacOS`），
出现「允许」审批按钮时自动点击；后台对话被侧栏标记「需要注意」时自动切过去批准再切回。
用户通过主窗口或顶部菜单栏浮窗「开始/暂停」自行控制。

### v1.2 改动记录
- 修复后台审批双倍计数 Bug：移除日志关键词匹配累加，改为 `AXUIElementPerformAction` 返回 `.success` 时经 `onApprove(1)` 精确计数。
- 重构原生 SwiftUI 主窗口（460×530，浅色/深色自适应）+ `NSStatusItem + NSPopover` 菜单栏常驻浮窗（关闭主窗口不退出）。
- 新增「后台对话自动切换批准」独立开关（`autoSwitchBackground`）与结构化语义日志（支持打开 `app.log` / 清空）。
- 补充真实 Retina 界面截图（`docs/screenshots/`）并完善 `README.md`。

## 关键位置

- GitHub 仓库（公开）：https://github.com/dingjinhao-gif/gemini-approver
  - Release v1.1 附件 `GeminiApprover-1.1.dmg`（v1.2 需在本机执行 `./build-dmg.sh` 后上传）
- 本机仓库根：`~/gemini-approver/`（已 git init 并关联 origin，可继续改）
- 本机已安装 App：`~/Applications/Gemini批准助手.app`（v1.1，已授权，本机运行 `./build-dmg.sh` 即可无损升级到 v1.2）
- App 运行日志：`~/gemini-approver/app.log`
- 源码单文件：`app-src/GeminiApprover.swift`（SwiftUI App，含全部监视逻辑）
- 命令行版：`gemini_v3.swift` + `start.sh`/`stop.sh`（无界面，调试用）
- 打包脚本：`build-dmg.sh`（编译 swiftc → 签名 → 打 dmg，一条龙）

## 核心原理（改动前必读）

1. **全程只用 macOS Accessibility API**（AXUIElement），不注入进程、不联网。
2. 审批按钮的识别特征：role=AXButton 且 description 含「允许」，
   完整形态是「允许，键盘快捷键为 Command Return」；拒绝按钮 description 是「拒绝，键盘快捷键为 Escape」。
   按钮的 name/title/value 全是空的，**只有 description 可靠**，别走弯路。
3. 后台对话内容**不在渲染树里**（单窗口只渲染活动对话），扫描永远扫不到。
   正确做法：读侧栏 AXOutline 里对话按钮的 description，格式 `“对话名”，状态`，
   状态出现「注意/等待/输入」→ AXPress 切过去 → 点允许 → 切回原对话。
4. Electron/Chromium 的无障碍树按 IPC 逐节点收费，Gemini 忙时全量扫描要 4-8 秒。
   优化手段：跳过 AXStaticText/AXImage 子树；前台快速通道用视口剪枝
   （只遍历与窗口相交的子树）。即便如此也别指望低于 1 秒。
5. 隐藏（零尺寸）按钮也可以 AXPress，不用要求可见——这是后台审批能点的关键。

## 权限/签名坑（最重要）

- App 需要自己的辅助功能授权，与 Devin/终端的授权无关。
- **已改用自签名证书 `GeminiApprover Code Signing`**（在本机登录钥匙串），
  designated requirement 是 `identifier + certificate leaf`，所以重编译/升级后授权不失效。
  千万别退回 ad-hoc 签名（cdhash 每次编译都变，授权必失效）。
- 证书生成/导入的坑：openssl 自签证书必须带 `keyUsage=critical,digitalSignature`
  和 `extendedKeyUsage=critical,codeSigning`，否则 keychain 不认可签名身份；
  `security add-trusted-cert` 需要用户交互会失败，但**不需要**——codesign 直接用不信任的证书也能签。
- 本机授权过程遗留知识：tccutil reset 后，系统设置里开关可能显示开但实际无效，
  需要关→开重新打一次，然后**重启 App** 才生效。v1.1 本机已完成授权，不用再动。
- 接收分享的机器：每台首次都要手动授权一次 + 右键打开绕过 Gatekeeper（未公证）。

## 锁屏边界（v1.1 的解决方案）

macOS 锁屏/屏保后一切 AX 读取点击都被系统禁止，无法绕过。
v1.1 方案：监视期间持 `IOPMAssertionTypePreventUserIdleDisplaySleep` 电源断言阻止自动锁屏，
暂停/退出自动释放。界面有勾选可关。限制：手动锁屏（Ctrl+Cmd+Q）和合盖睡眠依然无解。
断言进程退出自动释放，所以不用做退出清理。

## 已验证的实测数据

- 前台审批 1-3 秒内点击；后台对话审批含切换 3-4 秒
- 侧栏状态扫描很轻（几十节点），重扫描只在需要时发生
- 防睡眠断言：`pmset -g assertions` 可见 `pid(GeminiApprover) PreventUserIdleDisplaySleep`
- 崩溃自重启/Gemini 重启重连只在命令行版有；App 版暂未实现崩溃守护（SwiftUI 单进程）

## 待办/已知不足

- App 版没有崩溃自启（可以加 launchd KeepAlive 或 watchdog，但 launchd 启动的进程要重新授权）
- 侧栏里无引号格式的旧对话（普通聊天）不参与状态检测；如果它们也能产生审批，会漏
- 切换对话批准时会短暂打断用户正在进行的输入（设计上无解，用户已接受）
- 未做开机自启；未公证（要分享面广的话需要 $99 开发者账号做 notarization）
- 扫描在 Gemini 高负载时可能退化到 5-8 秒一轮，AXObserver 推送代替轮询是潜在优化但未验证

## 快速上手（新会话）

```bash
cd ~/gemini-approver
git log --oneline | head -5      # 看历史
./build-dmg.sh                   # 改完源码后重打包（自动编译+签名+出dmg）
```

发布后记得：`gh release create vX.Y /tmp/GeminiApprover-X.Y.dmg`（注意上传文件名用 ASCII，
中文文件名会被 gh 清洗成乱码，本地 cp 一份再传）。
