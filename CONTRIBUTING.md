# 参与贡献 / Contributing

[中文首页](README.zh-CN.md) · [English](README.md) · [安全反馈 / Security](SECURITY.md)

欢迎改进翻译、文档和测试。报告故障时，请写明App与Gemini各自的版本、语言、macOS、芯片和安装来源。用虚构标题或临时目录复现，附最短步骤、实际状态和预期结果。请尊重不同经验的参与者，讨论具体行为，避免公开他人的数据。

## 本地运行

在Mac安装带Swift 6的Xcode或Command Line Tools和Python 3。打开终端，进入自己的fork目录。运行以下命令无需启动Gemini或接通真实中继。离线发布测试需要`jq`。

```bash
bash tests/run.sh
./build.sh
./build-dmg.sh
bash tests/verify-package.sh "GeminiApprover-$(cat VERSION).dmg"
```

`./build.sh`只编译命令行版。`./build-dmg.sh`默认只打包。如需安装到`~/Applications`，另加`--install`。重新构建后系统可能要求重新授权。不要为跑测试启动`./start.sh`，它会真的点击。

| 改动范围 / Change | 单独运行 / Targeted checks |
| --- | --- |
| 界面、权限和启停 / UI and lifecycle | `bash tests/check-app-state.sh` |
| 翻译、占位符和复数 / Translations and plurals | `bash tests/check-localization.sh` |
| 对话识别和点击复核 / Chat matching | `bash tests/check-approval.sh` |
| 中继和回执 / Relay and receipts | `bash tests/check-bridge.sh` · `bash examples/run.sh` |
| 文档链接和样例 / Docs and examples | `bash tests/check-docs.sh` |

## 提交前

- 一次解决一个问题。说明之前的行为、改动后的结果、测试命令和仍未测试的部分。涉及默认设置、权限或升级时请写清变化。
- 修改识别规则时，用[模拟辅助功能树](tests/ApprovalTests.swift)提供一个应该匹配和一个必须跳过的样例。请勿提交真实树、聊天记录、文件路径和命令输出。
- 修改界面时按[翻译指南](docs/internationalization.md)生成中英文截图。修改协议时同步两份协议、样例和旧客户端兼容说明。新Swift文件请加入`scripts/swift-sources.sh`里的相应目标。
- 只提交有权按[MIT许可](LICENSE)分享的改动。新图标、背景或其他第三方素材须附来源和许可。不要提交签名证书、私钥、真实队列或构建产物。

[架构和可选窗口测试](docs/architecture.md) · [兼容性记录](docs/compatibility.md) · [历史交接记录](HANDOFF.md)

## English

Contributions to translations, docs, tests and code are welcome. Use a Mac with Swift 6, Python 3 and, for the offline release rehearsal, `jq`. Run the four commands above from the repository root or pick a targeted check from the table. The build does not install the app by default. **Do not use `./start.sh` as a test. It sends real clicks.**

Describe the behavior before and after your change, permission or upgrade impacts, what you ran and what remains untested. Include both apps’ versions and languages. Use fictional titles and temporary folders. Keep discussions respectful and remove private data, paths, credentials and command output.

For recognition changes, include positive and negative fixtures. Include [localized screenshots](docs/internationalization.md) for UI changes. Keep both protocol guides, the runnable example and backward compatibility in sync. Add Swift files to the shared source list. Only submit material you can share under the [MIT license](LICENSE). Include attribution and license information for third-party assets.
