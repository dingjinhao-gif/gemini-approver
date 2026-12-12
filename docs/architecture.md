# 架构与验证 / Architecture and tests

[参与贡献](../CONTRIBUTING.md) · [兼容性记录](compatibility.md)

## 从按钮到点击

1. [GeminiApprover.swift](../app-src/GeminiApprover.swift)把同一个[AppState](../app-src/AppState.swift)交给主窗口和菜单栏。主线程管理授权、偏好和显示状态。[菜单面板](../app-src/MenuBarPanel.swift)与[主窗口](../app-src/MainWindowPlacement.swift)各自处理多屏位置。
2. 用户开始预览或审批时，App先取得当前用户的审批锁，再在后台读取Gemini的辅助功能树。[ApproverCore](../app-src/ApproverCore.swift)检查窗口、对话名、选中行、按钮描述和附近控件。预览只报告当前对话的候选项。
3. 真正点击前再次核对目标和当前运行状态。点过的同一请求持续出现时，等待界面更新。后台切换是单独选项，近期操作、手动切换或身份不明都会影响本轮检查。
4. [命令行入口](../gemini_v3.swift)使用同一个审批核心。[WatcherSession](../app-src/WatcherSession.swift)处理就绪信号和监督进程退出。[ProcessLease](../app-src/ProcessLease.swift)用不同的锁控制审批实例与桌面操作。GUI和CLI分别启停。

## 从文件到回执

[BridgeWatcher](../app-src/BridgeWatcher.swift)有独立的启停流程。启用前先检查收件箱。领取任务后记录已用ID和执行状态，最多同时运行四项。命令完成后归档请求并写出结果，投递失败时暂存重试。进程在执行期间退出时，先检查真实效果再决定是否重试。详见[协议](../BRIDGE.md)和[临时目录示例](../examples/README.md)。

[axtool](../app-src/axtool.swift)与审批共用桌面操作锁。锁只协调参与该机制的程序。其他工具和手动操作仍可能改变界面。[FileLog](../app-src/FileLog.swift)管理图形版日志，[隐私指南](zh-CN/privacy.md)列出各目录、清理范围和保留期限。

## 可选的原生窗口检查

在已有辅助功能权限的终端中运行。测试只向自己创建的子进程窗口发送点击，界面会短暂显示。每个界面语言分别使用中文和英文按钮，检查预览零点击、连续三轮只点一次。无需给CI授权。

```bash
(
  set -eu
  source scripts/swift-sources.sh
  work=$(mktemp -d)
  trap 'rm -f "$work/ax-window" && rmdir "$work"' EXIT
  swiftc -parse-as-library -D LOCALIZATION_TESTING "${approval_sources[@]}" tests/AXWindowTests.swift -o "$work/ax-window"
  for language in en zh-Hans; do
    GEMINI_TEST_LANGUAGE="$language" "$work/ax-window"
  done
)
```

## English

The UI shares one AppState. Both GUI and CLI acquire an exclusive approval lease and use ApproverCore for identity checks and click suppression. Preview observes the current chat. Execution revalidates the target. Desktop actions have a separate lease shared with `axtool`.

The optional file relay runs independently. A request moves through intake, ID tracking, execution, archival and delivery. Check the [protocol](../BRIDGE.en.md) and [temporary example](../examples/README.en.md) before changing this flow.

The command above needs an already authorized terminal. It opens only test windows and checks four combinations of app and button languages. It never targets Gemini. See [compatibility notes](compatibility.md) for the limits of these checks.
