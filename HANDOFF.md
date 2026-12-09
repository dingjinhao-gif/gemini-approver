# Gemini 批准助手 — 交接文档

最后更新：2026-12-09（v1.3.0 已发布：命令文件中继）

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

## v1.2 完成情况（2026-12-08 收尾会话）

全部完成：
1. ✅ 已推送 GitHub（commit 至 `a7b9b70`，含 .gitignore 补丁）；gemini-code 碎片已清理并加入 .gitignore
2. ✅ `./build-dmg.sh` 已在无沙箱环境跑通，`~/Applications/Gemini批准助手.app` 已升级 v1.2
3. ✅ 实机验证结果：
   - 辅助功能授权无缝沿用（同一自签证书），无授权横幅，界面显示「已授权」
   - 主窗口结构完整：状态卡/三格指标/双开关/实时日志区齐全
   - 关闭主窗口后进程常驻，菜单栏图标（描述「Gemini 批准助手」）存在
   - 浮窗可正常点开，内容布局正确（用户截图确认）
   - 注意：NSPopover 对 AX 查询不可见（window_count=0 属正常现象，不是 bug），自动化测试勿踩坑
4. ✅ GitHub Release v1.2 已发布：https://github.com/dingjinhao-gif/gemini-approver/releases/tag/v1.2
5. 未验证项（需真实审批场景，留待观察）：双倍计数修复的实际效果（+1 而非 +2）、
   后台切换开关关闭时的行为——逻辑已审查，待 Gemini 实际使用中确认

## 关键位置

- GitHub 仓库（公开）：`dingjinhao-gif/gemini-approver`
  - 当前线上最新 Release：v1.3.0（`GeminiApprover-1.3.0.dmg`）
- 本机仓库根：`~/gemini-approver/`（本地 `main` 领先 `origin/main`）
- 本机已安装 App：`~/Applications/Gemini批准助手.app`（当前为 v1.3.0，含命令中继）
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

## 命令文件中继（v1.3.0）

- 用途：Gemini 沙箱执行不了的操作（钥匙串/~/Applications/git push 等），经文件中继由本机代办，
  用户明确指定**无黑名单、说什么执行什么**，审计靠 ~/gemini-bridge/done/ 归档 + app.log。
- 协议全文在仓库 `BRIDGE.md`；App 设置卡有「中继协议说明」复制按钮，粘贴给 Gemini 对话即启用。
- 实现要点（`BridgeWatcher`）：
  - 独立线程 1.5s 轮询 inbox，先 move 到 done/ 再执行（claim 语义防重跑）；
  - 每条命令独立线程并行执行，Process + 双管道异步读取防 pipe 死锁；
  - 超时默认 300s 上限 3600s，先 terminate 再 SIGKILL；结果原子写入 outbox；
  - stdout/stderr 截断保留末尾 64KB。
- 与「开始/暂停」解耦：中继由独立开关控制、App 启动即激活（即使未开启自动批准）。
- 已实测：exit_code/stdout/stderr/cwd/timeout(3s kill sleep30)/归档全通过。
- 注意：~/gemini-bridge 不在仓库内，是运行目录；清理 done/ 归档可定期手动删。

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

## git push 网络坑（本次实测）

走 FlClash 代理时，含较大二进制（如图标 2MB+）的 push 会报 HTTP 400 / sideband disconnect。
解法：`git -c http.postBuffer=2147483648 push origin main`（单次非分块传输），一次即过。
Release 附件上传（gh release upload/create）不受此影响。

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

## 2026-12-09 v1.3.1 中继重启修复

- **bug**: 中继开关关掉再打开不生效——`bridge.start()` 的 guard(`thread 仍存活则 return`）在 `runningFlag = true` 之前执行，旧线程存活时提前返回，flag 永远 false。修复：flag 赋值移到 guard 之前。
- 端到端演练通过（协议格式 proto-test：exit_code/stdout/cwd/git 输出全对）。中继协议已嵌入 `~/code/custo/AGENTS.md` 与 `~/qishui_work/HANDOFF_LATEST.md`(custo 的 AGENTS.md 是 untracked 本地文件，未提交属正常）。
- 教训：gh 上传中文名 dmg 会被清洗成 `Gemini.-x.x.x.dmg`，需额外上传 ASCII 命名副本。

## 2026-12-09 v1.3.2 中继进程组击杀 + fd 泄漏修复

- **审查发现两个问题并修复**（均为 v1.3.0 引入）:
  1. 超时只杀 bash 不杀子进程树 → 改用 `posix_spawn` + `POSIX_SPAWN_SETPGROUP`,bash 自成进程组，超时 `kill(-pid, SIGTERM/SIGKILL)` 整组连根杀。被信号杀死时 exit_code 按 bash 惯例报 128+sig（如 SIGTERM=143)。
  2. **并发请求的 fd 竞争**：同一扫描轮的两个请求在各自线程并发 spawn，后 spawn 的子进程会继承前一个尚未关闭的管道写端 → 快命令的 stdout EOF 被慢命令拖住（实测 echo 耗时 3s)。加 `POSIX_SPAWN_CLOEXEC_DEFAULT` 修复（注意：该 flag 必须在 file actions 里显式 dup2 stdout/stderr，否则连标准 fd 都会被关）。
- **posix_spawn 在 Swift 的坑**:`posix_spawnattr_t` 是不透明指针，须 `var attrs: posix_spawnattr_t? = nil` 再 init;`envp` 传 nil **不继承**父进程环境（裸 PATH、空 HOME)，必须用 `ProcessInfo.processInfo.environment` 显式构造 `_NSGetEnviron` 在 Swift 不可用。
- 删掉了死代码 activeTasks/lock。
- 验证：并发快命令 0.21s（不再被拖）、进程树超时连根杀 NO_ORPHANS、exit 143 正确。

## 2026-12-09 v1.4.0 浮窗功能对齐 + Dock 图标隐藏

- 菜单栏浮窗补齐主窗口全部控制项：中继开关、复制协议、重置计数、日志文件/清空、未授权警告行+去授权按钮。
- 新增「在 Dock 中显示图标」开关（主窗口+浮窗都有，UserDefaults `showInDock` 持久化，默认开）：关掉后 `NSApp.setActivationPolicy(.accessory)`,Dock/Cmd-Tab 不再占位，只留菜单栏图标。重开窗口途径：菜单栏图标→打开主窗口，或 Launchpad/Finder 再点一次 App(applicationShouldHandleReopen 会拉窗）。
- 注意：菜单栏图标可能被刘海挤掉（本机 14 寸 MBP 实测，系统把放不下的图标乱停放在 x=80/134/591 等垃圾坐标，截图里中间"空白"其实是刘海遮挡区，截图会渲染被遮像素造成有空位的错觉）。排查方法：扫各进程 AXExtrasMenuBar 的 AXPosition,x<856(刘海右缘)的基本不可见。
