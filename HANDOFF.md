# Gemini 批准助手 — 交接文档

最后更新：2026-12-08（v1.2 开发完成，待本机推送与打包实测）

## 这是什么

macOS 菜单级小工具：监视 Gemini.app（bundle id `com.google.GeminiMacOS`），
出现「允许」审批按钮时自动点击；后台对话被侧栏标记「需要注意」时自动切过去批准再切回。
用户通过主窗口或顶部菜单栏浮窗「开始/暂停」自行控制。

## 本次会话已完成（v1.2，已提交本地 commit `9aa44bc`）

1. **修复双倍计数 Bug（`app-src/GeminiApprover.swift`）**：
   - 原 v1.1 在 `AppState.init()` 里通过日志关键词 `msg.contains("批准") || msg.contains("点击允许")` 累加计数；后台审批每点 1 次会连打两条日志（`点击允许 ...` + `「对话名」批准 1 个`），导致计数翻倍。
   - 现改为在 `ApproverCore.clickAllows()` 中仅当 `AXUIElementPerformAction` 返回 `.success` 时经 `onApprove(1)` 精确 `+1`，前后台口径统一；右键「已批准」卡片可手动重置计数。
2. **重构原生 macOS SwiftUI 界面 + 菜单栏常驻浮窗（`app-src/GeminiApprover.swift`）**：
   - 主窗口（460×530，完整适配浅色/深色模式）：顶部未授权引导横幅、状态主卡片（实时显示 `Gemini.app` 连接状态 + 胶囊「开始/暂停」按钮，保留回车快捷键）、三格指标栏（已批准次数 / 辅助功能 / 屏幕防锁屏）、分组 Switch 设置卡、带语义色点与「打开文件 / 清空」按钮的结构化实时日志。
   - 新增「后台对话自动切换批准」独立开关（`autoSwitchBackground`），关闭后仅监视前台，不打断用户输入。
   - 新增顶部菜单栏浮窗（`NSStatusItem + NSPopover`，原生兼容 macOS 12+ 与 Swift 5.8），关闭主窗口后自动常驻菜单栏，退出时自动释放电源断言。
   - 已用本机 `swiftc -O -parse-as-library` 验证**零警告、零错误编译通过**。
3. **完善文档与真实 Retina 截图**：
   - 新增 4 张由真实 SwiftUI 视图离屏渲染的 2x Retina 截图（`docs/screenshots/main-light.png`、`main-dark.png`、`menubar-popover.png`、`permission-guide.png`），均已逐张核验。
   - 重写 `README.md` 并嵌入 4 张截图；同步更新 `使用说明.txt` 与 `build-dmg.sh` 版本号至 `1.2`。

## 未完成事项（接手后优先处理）

1. **尚未推送到 GitHub**：
   - 本地 `main` 分支（commit `9aa44bc`）领先 `origin/main` 1 个提交（加上本次更新 `HANDOFF.md` 需再 commit 一次）。
   - 原因：沙箱无法访问 macOS 登录钥匙串里的 GitHub HTTPS 凭据，执行 `git push` 报 `Device not configured`。
   - 处理：在本机终端执行 `cd ~/gemini-approver && git push origin main`。
2. **尚未在本机签名、安装 v1.2 与生成 `Gemini批准助手-1.2.dmg`**：
   - 原因：沙箱无法访问登录钥匙串自签名证书 `GeminiApprover Code Signing` 及 `~/Applications/`。
   - 当前状态：`~/Applications/Gemini批准助手.app` 仍是 **v1.1**，目录下尚未生成 `Gemini批准助手-1.2.dmg`。
   - 处理：在本机终端执行 `cd ~/gemini-approver && ./build-dmg.sh`。
3. **尚未实机启动验证 v1.2**：
   - 本机打包后需启动 `~/Applications/Gemini批准助手.app`，实测以下 5 项：
     - 辅助功能授权是否无缝沿用（同一证书 `GeminiApprover Code Signing`）；
     - 浅色/深色模式下主窗口与菜单栏浮窗布局是否正常；
     - 关闭主窗口后是否常驻菜单栏、点击浮窗「打开主窗口」能否正常唤起；
     - 后台审批 1 次时「已批准」是否精确 `+1`（不再 `+2`）；
     - 关闭「后台对话自动切换批准」开关后是否只点前台、不切对话。
4. **尚未发布 GitHub Release v1.2**：
   - 本机打包出 `Gemini批准助手-1.2.dmg` 并实测无误后，再复制到 `/tmp/GeminiApprover-1.2.dmg`（必须 ASCII 文件名）并用 `gh release create v1.2` 发布。
5. **目录遗留未跟踪文件未处理**：
   - 仓库根目录存在 8 个未跟踪临时文件 `gemini-code-17967189*.swift`，本次未提交也未删除，待确认是否清理或加入 `.gitignore`。
6. **后续可选打磨**：
   - `README.md` 里的「Releases」目前是文字提示，如需直接跳转链接可在本地补上。
   - `permissionBanner` 中「打开授权设置」按钮目前仍为 `.borderedProminent`，如失焦态觉得对比度偏弱可按需改为自定义蓝底圆角按钮。

## 关键位置

- GitHub 仓库（公开）：`dingjinhao-gif/gemini-approver`
  - 当前线上最新 Release：v1.1（`GeminiApprover-1.1.dmg`）；v1.2 待本机打包后发布
- 本机仓库根：`~/gemini-approver/`（本地 `main` 领先 `origin/main`）
- 本机已安装 App：`~/Applications/Gemini批准助手.app`（目前仍为 v1.1，运行 `./build-dmg.sh` 覆盖升级至 v1.2）
- App 运行日志：`~/gemini-approver/app.log`
- 源码单文件：`app-src/GeminiApprover.swift`（SwiftUI App + 菜单栏浮窗，含全部监视逻辑）
- 界面截图目录：`docs/screenshots/`（4 张 Retina PNG）
- 命令行版：`gemini_v3.swift` + `start.sh`/`stop.sh`（无界面，调试用）
- 打包脚本：`build-dmg.sh`（编译 swiftc → 签名 → 打 v1.2 dmg，一条龙）

## 核心原理（改动前必读）

1. **全程只用 macOS Accessibility API**（AXUIElement），不联网。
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
6. **编译器约束**：本机 `swiftc` 为 Swift 5.8，请勿使用 Swift 5.9+ / macOS 14+ 独有 SwiftUI API。

## 权限/签名坑（最重要）

- App 需要自己的辅助功能授权，与 Devin/终端的授权无关。
- **已改用自签名证书 `GeminiApprover Code Signing`**（在本机登录钥匙串），
  designated requirement 是 `identifier + certificate leaf`，所以重编译/升级后授权不失效。
  千万别退回 ad-hoc 签名（cdhash 每次编译都变，授权必失效）。
- 证书生成/导入的坑：openssl 自签证书必须带 `keyUsage=critical,digitalSignature`
  和 `extendedKeyUsage=critical,codeSigning`，否则 keychain 不认可签名身份；
  `security add-trusted-cert` 需要用户交互会失败，但**不需要**——codesign 直接用不信任的证书也能签。
- 本机授权过程遗留知识：tccutil reset 后，系统设置里开关可能显示开但实际无效，
  需要关→开重新打一次，然后**重启 App** 才生效。本机已完成授权，只要继续用同一证书签名就不用再动。
- 接收分享的机器：每台首次都要手动授权一次 + 右键「打开」（未公证）。

## 锁屏边界（v1.1 的解决方案）

macOS 锁屏/屏保后一切 AX 读取点击都被系统禁止。
方案：监视期间持 `IOPMAssertionTypePreventUserIdleDisplaySleep` 电源断言阻止自动锁屏，
暂停/退出自动释放。界面有开关可关。限制：手动锁屏（Ctrl+Cmd+Q）和合盖睡眠依然无解。
断言进程退出自动释放，同时 `applicationWillTerminate` 也会主动释放。

## 已验证的实测数据

- 前台审批 1-3 秒内点击；后台对话审批含切换 3-4 秒
- 侧栏状态扫描很轻（几十节点），重扫描只在需要时发生
- 防睡眠断言：`pmset -g assertions` 可见 `pid(GeminiApprover) PreventUserIdleDisplaySleep`
- 崩溃自重启/Gemini 重启重连只在命令行版有；App 版暂未实现崩溃守护（SwiftUI 单进程）

## 长期已知不足 / Backlog

- App 版没有崩溃自启（可以加 launchd KeepAlive 或 watchdog，但 launchd 启动的进程要重新授权）
- 侧栏里无引号格式的旧对话（普通聊天）不参与状态检测；如果它们也能产生审批，会漏
- 切换对话批准时会短暂打断用户正在进行的输入（v1.2 已加「后台对话自动切换批准」开关缓解）
- 未做开机自启；未公证（要分享面广的话需要 $99 开发者账号做 notarization）
- 扫描在 Gemini 高负载时可能退化到 5-8 秒一轮，AXObserver 推送代替轮询是潜在优化但未验证

## 快速上手（本机接手命令）

```bash
cd ~/gemini-approver
git status -s                                             # 确认本地提交状态
git push origin main                                      # 推送 v1.2 到 GitHub
./build-dmg.sh && open ~/Applications/Gemini批准助手.app   # 签名安装并启动实测

# 实测无误后发布 GitHub Release v1.2（注意用 ASCII 文件名）：
cp Gemini批准助手-1.2.dmg /tmp/GeminiApprover-1.2.dmg
gh release create v1.2 /tmp/GeminiApprover-1.2.dmg --title "v1.2" --notes "全新原生 macOS 界面与菜单栏浮窗，新增后台切换开关，修复双倍计数"
```
