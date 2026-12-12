# 翻译与界面检查 / Translation guide

[参与贡献](../CONTRIBUTING.md) · [English home](../README.md)

## 切换语言

1.7.0候选版支持简体中文和英文。可在macOS的“语言与地区”中为GeminiApprover指定语言，然后完全退出并重新打开App。系统按语言偏好顺序选择可用译本。没有匹配的译本时使用英文，繁体中文目前没有单独译本。

界面语言决定菜单、状态、提示和包内协议。Gemini可以选择另一种语言，预览会保留“允许”或“Allow”原文。切换界面语言不会增加可点击的按钮。安装和启动脚本仍包含中文信息，`axtool`保留原有输出。命令行监视器从可执行文件旁的`resources`目录取词，请一起保留。

## 修改译文

1. 普通消息放在`resources/en.lproj/Localizable.strings`和`resources/zh-Hans.lproj/Localizable.strings`。左侧中文键在两份表中保持一致，只改右侧译文。新消息在Swift中用`L("全部停止")`这类字符串字面量调用。保持完整句子，避免拼接几个词。
2. `%@`接收文字，`%lld`接收`Int64`数字。两种语言的参数数量、类型和顺序必须一致。会变化的英文名词在同目录的`Localizable.stringsdict`维护`one`和`other`，简体中文使用`other`。新增规则时覆盖0、1、2。
3. 不翻译`status`、`submission_id`、文件名、命令行选项、偏好键、用户输入和协议中的命令。翻译任务提示时保留任务ID。协议正文分别维护在[中文](../BRIDGE.md)和[英文](../BRIDGE.en.md)文件里。
4. 新增语言时，同步检查`app-src/Localization.swift`中的支持列表、地区和回退规则、构建脚本中的资源复制、包内协议、资源检查和包测试。Gemini识别规则在`ApproverCore.swift`中独立维护。增加规则时请提交脱敏正反例。

## 生成原生界面截图

在仓库根目录、已登录图形桌面的Mac上运行。测试使用临时队列和模拟的授权、对话与点击，不启动真实监视器。终端最后会显示截图目录。

```bash
(
  set -eu
  source scripts/swift-sources.sh
  output=$(mktemp -d)
  swiftc -parse-as-library -D APP_TESTING "${app_sources[@]}" tests/AppStateTests.swift -o "$output/app-tests"
  for language in en zh-Hans; do
    GEMINI_TEST_LANGUAGE="$language" "$output/app-tests" "$output/$language"
  done
  GEMINI_PSEUDO=1 GEMINI_TEST_LANGUAGE=en "$output/app-tests" "$output/long"
  echo "$output"
)
```

检查530×585主窗口、320点宽菜单、设置、队列审阅和任务弹窗。`long`把译文加长约30%，便于发现拥挤、重叠和截断。检查VoiceOver能否读出任务ID及操作。只挑需要的截图提交，先检查其中的临时路径和姓名。

## English

Choose an app language in macOS Language & Region and quit and reopen the app. The first available preference wins. English is the fallback. Gemini’s own language is independent. Preserve the target button’s original label.

Edit values in both `Localizable.strings` files. Use `%@` for text and `%lld` for `Int64`, in the original order. Keep plural rules in `Localizable.stringsdict` and test 0, 1 and 2. Leave protocol keys, user content and CLI flags intact.

Run `bash tests/check-localization.sh` and `bash tests/check-app-state.sh`. On a Mac with a graphical session, the script above creates native screenshots with simulated activity in two languages and with expanded text. Review narrow windows, task labels with VoiceOver and any personal data before sharing.
