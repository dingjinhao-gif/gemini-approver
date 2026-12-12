<p align="center"><img src="app-src/AppIcon.png" alt="" width="88"></p>

# GeminiApprover

[English](README.md) · **简体中文** · [快速上手](docs/zh-CN/quick-start.md) · [按提示排障](docs/zh-CN/troubleshooting.md)

GeminiApprover是一个macOS菜单栏工具，能在Mac版Gemini里找到“允许”按钮。你可以先预览会点哪里，再决定是否让它自动点击。项目由社区独立开发，与Google无隶属关系。

## 先选版本

| 版本 | 打开后会发生什么 |
| --- | --- |
| [下载1.6.1](https://github.com/dingjinhao-gif/gemini-approver/releases/tag/v1.6.1) · [同版本说明](docs/releases/1.6.1.md) | **自动启动本机命令中继。** 打开前请检查`~/gemini-bridge/inbox/`。暂停审批只能停止点击。 |
| [1.7.0候选版](docs/releases/1.7.0.md) · 本分支源码 | 首次启动时，自动审批已暂停，中继已关闭。预览只读取当前对话，不点击、不切换。 |

中继会用**你的macOS账户**执行命令。接收期间，能向收件箱提交有效文件的程序都可能触发执行。只用审批时，可以一直关闭中继。

## 试用1.7.0

需要macOS 12或更新版本和Mac版Gemini。准备好带Swift 6的Xcode或Command Line Tools以及Python 3，在本仓库根目录运行`./build-dmg.sh`。打开生成的DMG，把App拖到“应用程序”。本机构建默认使用临时签名，未经Apple公证。旧版用户请先看[兼容性记录](docs/compatibility.md)和[升级步骤](docs/zh-CN/quick-start.md)。

1. 在Gemini中打开一个对话。点菜单栏的盾牌图标，打开主窗口，授予辅助功能权限。
2. 选择“只预览匹配结果”，点“开始预览”。对照最近活动里的按钮原文与Gemini里的请求。
3. 确定愿意自动允许操作后，停止预览，点“切换为自动审批”，再点“开始审批”。App无法判断每次操作会有什么后果。

**点“全部停止”**会暂停图形版审批并停止接收新命令。点“查看任务”检查仍在运行的命令。关闭窗口后App仍在运行，请从菜单栏退出。如果还启动了命令行监视器，需在原目录运行`./stop.sh`。

| 浅色 | 深色 |
| --- | --- |
| ![正在监视当前对话，中继关闭](docs/screenshots/main-light.png) | ![深色模式下的相同操作](docs/screenshots/main-dark.png) |

截图使用原生界面和模拟活动记录。[查看菜单栏与授权步骤](docs/zh-CN/quick-start.md)。

## 详细说明

- [隐私、数据位置与卸载](docs/zh-CN/privacy.md) · [设置、任务和命令行](docs/zh-CN/reference.md)
- [命令中继协议](BRIDGE.md) · [在临时目录运行一个示例](examples/README.md)
- [参与贡献](CONTRIBUTING.md) · [私下反馈安全问题](SECURITY.md) · [架构与测试](docs/architecture.md) · [翻译指南](docs/internationalization.md)
- [更新日志](CHANGELOG.md) · [发布手册](docs/releasing.md) · [MIT许可证](LICENSE)
