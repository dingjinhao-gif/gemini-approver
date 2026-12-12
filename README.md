<p align="center">
  <img src="app-src/AppIcon.png" alt="GeminiApprover图标" width="96" />
</p>

# GeminiApprover

GeminiApprover是macOS上的Gemini桌面助手。它能识别Gemini.app对话里的“允许”按钮，并在你开启自动审批后代为点击。

**打开后点菜单栏的盾牌图标，可直接操作或打开主窗口。第一次使用时，自动审批已暂停，本机命令中继已关闭。** 只想减少手动点击，开启自动审批即可。中继会用你的本机账户执行命令，请按需单独开启。

| 你想做什么 | 从哪里开始 |
| --- | --- |
| 看看哪些按钮会被点击 | 在“自动审批”中选择“只预览匹配结果”，点“开始预览” |
| 自动处理当前对话 | 在自动审批模式下点“开始审批” |
| 也处理后台对话 | 在“审批设置”中开启“自动切换后台对话” |
| 让本机执行通过文件提交的命令 | 先读[中继协议](BRIDGE.md)，再点“开启中继…” |
| 停止图形版的自动操作 | 点“全部停止”，如果还有运行中的命令，选择等它完成或中断任务 |

## 安装与升级

App的部署目标为macOS 12及以上，安装包同时包含Apple Silicon和Intel版本。自动审批面向Mac上的Gemini.app（`com.google.GeminiMacOS`）。从源码构建和测试建议使用带Swift 6编译器的Xcode或Command Line Tools。

### 从发布页安装

在[Releases](https://github.com/dingjinhao-gif/gemini-approver/releases)选择对应版本的DMG，将App拖入Applications。不同版本的默认行为可能不同，下面的操作说明对应1.7.0源码。工具栏图标过多时，可以按住Command键拖动菜单栏图标来调整位置。

### 从源码安装

在仓库根目录运行下面的命令，生成`GeminiApprover-1.7.0.dmg`和`bin/axtool`。默认只打包。

```bash
./build-dmg.sh
```

打开DMG，将`GeminiApprover.app`拖入`Applications`。如果你更习惯把App装在个人应用程序目录，可以直接执行`./build-dmg.sh --install`，它会打包并安装到`~/Applications/GeminiApprover.app`。两种方式选一种，避免保留多份副本。

默认使用临时签名，适合本机开发和测试。重新构建后，系统可能要求重新授权。构建脚本不执行Apple公证。如果系统提示应用损坏或来源不明，请先核对来源，必要时从可信源码重新构建。

### 从旧版升级

1. 在旧App里检查运行中的中继任务，处理完毕后从菜单栏退出。关闭主窗口后App仍会运行。使用过命令行监视器的用户，还要在启动它的仓库目录运行`./stop.sh`。
2. 核对旧版所在目录。上游版本可能名为`Gemini批准助手.app`。请只保留一个正在使用的版本。`--install`会检查同名目标，遇到无关目录、链接、更高版本或仍在运行的目标App时停止安装。
3. 启动新App后检查辅助功能权限。首次使用新版中继时，先核对收件箱里有没有旧任务。旧版脚本调用`axtool`时也需要检查目标参数，详见下文。

## 第一次使用自动审批

1. 打开GeminiApprover和Gemini.app，在Gemini中打开一个对话。
2. 点菜单栏的盾牌图标，再点“请求授权”，在系统设置的“隐私与安全性”中允许GeminiApprover使用“辅助功能”。回到App点“重新检查”。
3. 建议先点“只预览匹配结果”，再点“开始预览”。预览只读取界面，不点击按钮或切换对话。可以在“最近活动”中核对匹配结果。
4. 确认范围后，点“停止预览”，选择“切换为自动审批”，再点“开始审批”。首次默认只监视当前对话。App会记住后续选择的模式和范围。
5. 要结束自动点击，点“暂停审批”。已发送给macOS的点击无法撤回。权限被撤销时审批会暂停，恢复授权后需手动开始。

**请只在你愿意自动允许操作的对话中开启审批。** App根据窗口、对话和按钮特征识别请求，无法判断请求内容是否符合你的意图。Gemini改变界面或语言后，建议先用预览复查。

| 主窗口·浅色 | 主窗口·深色 |
| --- | --- |
| ![浅色主窗口](docs/screenshots/main-light.png) | ![深色主窗口](docs/screenshots/main-dark.png) |

| 菜单栏面板 | 辅助功能授权引导 |
| --- | --- |
| ![菜单栏面板](docs/screenshots/menubar-popover.png) | ![辅助功能授权引导](docs/screenshots/permission-guide.png) |

[应用状态测试](tests/AppStateTests.swift)在临时目录中用原生界面和模拟会话生成上述截图。

### 状态与控制

- **本次点击**记录macOS报告点击成功的次数。Gemini是否完成后续任务，请在对应对话中核对。
- **等待确认**表示上次点击的结果还不明确。为避免重复点击，App会等请求消失或更新。长时间没有变化时，请暂停审批并检查Gemini中的原请求。
- **后台切换**会短暂改变你正在查看的对话。App会避开近期输入，确认目标后再点击，并尝试切回原对话。若你手动切走或身份无法确认，App会停止当前操作。
- **检查统计**在首次检查后出现在设置底部，可查看最近一轮耗时、后台检查次数、未匹配次数和因用户输入让路的轮数。这些统计只在本次运行中保留。
- **屏幕保持唤醒**默认关闭。按需开启后，App会在监视期间请求系统保留屏幕唤醒，暂停或退出时释放。手动锁屏或合盖后，界面自动化可能无法继续。
- **关闭窗口**会保留菜单栏中的App。再次打开App可唤回主窗口。要退出，请使用菜单栏面板中的“退出”。

## 本机命令中继

中继独立于自动审批。任何能向`~/gemini-bridge/inbox/`写入有效请求的程序，都可能让中继以你当前账户的权限执行命令。命令可能修改文件、访问网络或操作其他App。中继不会逐条询问，也无法仅凭文件判断提交者是否是Gemini。

1. 点“开启中继…”。有旧任务时，可以逐项点“查看命令”核对工作目录、超时和原文。默认选项“只接收新命令”会将积压请求移到`skipped/`，不会执行。要处理旧任务时逐项勾选，点击“开启并处理所选…”。未选中的请求也会跳过。
2. 需要时可单独开启“随App启动接收命令”。如果下次启动时存在旧请求，App会等待你检查队列。
3. 看到“接收中”后再提交新请求。点“查看任务”可以检查排队、运行和待投递的任务。点“查看协议”或“复制协议”可取得[与当前安装包一致的协议](BRIDGE.md)。
4. 点“停止接收”会停止领取新请求，同时关闭随App启动接收的选项。已运行的命令会继续收尾。要提前结束某一项，在“查看任务”中点它旁边的“中断…”。其他任务继续运行。中断不会撤销已经发生的文件或网络操作。

每个请求使用新的ID。中继最多同时运行4项任务，请求归档在`done/`，结果写入`outbox/`。结果暂时无法写出时会等待重试。遇到中断或结果缺失，请先核对命令是否已生效，再决定是否提交新请求。

### axtool界面自动化

App内置`axtool`。中继可直接调用，终端可使用构建生成的`bin/axtool`。界面操作需要辅助功能授权。扫描可能读取窗口文字，请留意扫描结果的保存位置和分享范围。

- `scan`读取可访问的界面元素。`click`默认按完整文字精确匹配，要求结果唯一。遇到多个候选项时先核对窗口和目标。
- `type`、`key`、`drag`、`clickxy`和`hover`需要用`--bundle`或`--pid`指定目标，并检查前台窗口。旧版省略目标的调用需要更新。
- `sequence`按顺序完成多步操作。它和自动审批共用桌面操作锁，避免两路操作交错。某步失败后，之前完成的操作仍然生效。

完整参数及请求、结果示例见[中继协议](BRIDGE.md)。

## 本地记录

“最近活动”展示本次运行的最近200条记录。“清空列表”会保留磁盘文件。图形版日志和已完成任务内容默认保留30天，可在设置中调整。中继在启用时检查过期记录，持续运行时约每天检查一次。日志在跨日写入时归档清理。命令正文及输出可能包含敏感信息，请避免在请求ID中写入账号或密钥。

需要删除磁盘记录时，打开“设置”并点“清理本地历史…”。这会删除图形版日志、已完成的请求和结果，保留去重记录、排队、运行中和待投递的任务。

| 位置 | 内容 |
| --- | --- |
| `~/gemini-approver/app.log` | 图形版运行日志，跨日写入时归档 |
| `~/gemini-bridge/` | 排队的请求、任务归档、结果和去重记录。清理历史时会保留已用ID |
| `~/Library/Application Support/GeminiApprover/Locks/` | 审批与桌面操作的进程锁，进程退出后由系统释放 |
| 仓库中的`gemini_v3.log` | 命令行监视器的独立日志，不受图形版的保留天数控制 |

## 命令行监视器

命令行版只负责自动审批。它与图形版共用审批核心和每用户独占锁，使用前先暂停图形版的审批或预览。首次运行会按需编译。请确认启动命令的终端已获得辅助功能权限。

```bash
./start.sh
tail -f gemini_v3.log
```

默认监视当前对话。按`Ctrl+C`只会退出日志查看，需执行`./stop.sh`停止监视器。要切换为包含后台对话的模式，请先停止再启动。

```bash
./stop.sh
./start.sh --background
```

启动脚本等到子进程确认就绪后才报告成功。权限不足或运行中撤权时会停止，恢复权限后需手动启动。监视器连续异常退出时，监督进程按1秒、2秒、4秒间隔最多重试三次。监督进程失联时，审批子进程也会退出。

## 开发与验证

```bash
bash tests/run.sh
./build.sh
./build-dmg.sh
bash tests/verify-package.sh GeminiApprover-1.7.0.dmg
```

`./build.sh`仅编译命令行版。`./build-dmg.sh`支持`GEMINI_APPROVER_SIGN_IDENTITY`指定签名身份、`GEMINI_APPROVER_OUTPUT_DIR`指定镜像目录、`GEMINI_APPROVER_INSTALL_DIR`指定显式安装时的目标目录。兼容旧参数`--no-install`。

回归测试使用模拟辅助功能树、替身进程和临时中继目录。安装包检查会只读挂载DMG，在临时目录测试首装、升级、拒绝降级和同名目录保护。发布前仍需实机检查Gemini界面识别、系统授权、键鼠事件以及目标系统上的运行情况。

已授权辅助功能的Mac终端可选跑一次原生窗口检查。它只对测试程序自行创建的窗口执行点击，检查预览零点击、执行一次、按钮持续出现时不重复点击。此项不在CI中运行。

```bash
work=$(mktemp -d)
swiftc -parse-as-library app-src/ApproverCore.swift tests/AXWindowTests.swift -o "$work/ax-window"
"$work/ax-window"
```

| 模块 | 责任 |
| --- | --- |
| [GeminiApprover.swift](app-src/GeminiApprover.swift)、[MenuBarPanel.swift](app-src/MenuBarPanel.swift)和[MainWindowPlacement.swift](app-src/MainWindowPlacement.swift) | 主窗口、菜单栏和交互 |
| [AppState.swift](app-src/AppState.swift) | 界面状态、偏好、权限及后台任务生命周期 |
| [ApproverCore.swift](app-src/ApproverCore.swift) | 读取Gemini界面、确认目标、预览和点击 |
| [ProcessLease.swift](app-src/ProcessLease.swift) | 跨进程协调审批和桌面操作 |
| [BridgeWatcher.swift](app-src/BridgeWatcher.swift)和[FileLog.swift](app-src/FileLog.swift) | 中继调度、命令执行、结果投递及日志管理 |
| [axtool.swift](app-src/axtool.swift) | 界面扫描、键鼠操作和多步操作 |
| [gemini_v3.swift](gemini_v3.swift)和[WatcherSession.swift](app-src/WatcherSession.swift) | 命令行入口、启动确认和监督进程退出检测 |

## 更新日志

### v1.7.0

- 主窗口可缩放，菜单栏与主窗口分别显示审批和中继状态。保留菜单栏启动、窗口位置记忆和DMG拖拽布局。
- 审批新增只读预览，默认只处理当前对话。点击前复核请求，结果不明时暂缓重复点击。图形版和命令行版互斥。
- 中继默认关闭。旧命令可逐项核对、选择和跳过。支持单项中断、独立回执、数据保留期限和历史清理。
- 升级脚本需要留意两项变化。`axtool`的键鼠命令要求指定目标应用，`./build-dmg.sh`默认只构建，安装时加`--install`。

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
