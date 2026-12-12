# 兼容性记录 / Compatibility

[中文首页](../README.zh-CN.md) · [English](../README.md)

GeminiApprover 1.7.0的构建目标为macOS 12及以上。DMG中的App和`axtool`都包含Apple Silicon和Intel两套代码。审批识别面向Mac版Gemini（`com.google.GeminiMacOS`）。浏览器中的Gemini不在测试范围。

The 1.7.0 candidate targets macOS 12+ on Apple Silicon and Intel. The desktop Gemini app is required for approvals. The deployment target describes the build. Actual hardware coverage is recorded below.

## 2026-12-12 · Apple Silicon · macOS 27.2.1 · Swift 6.4

| 范围 / Scope | 已验证 / Verified | 还没验证 / Gaps |
| --- | --- | --- |
| 1.7.0候选版 / Candidate | 检查App和工具的双架构、最低系统版本、临时签名和两种语言的协议。Both binaries, deployment targets, ad hoc signatures and bundled guides checked. | Intel、macOS 12真机及Apple正式公证。No Intel or macOS 12 runtime test, no production notarization. |
| 1.6.1 → 1.7.0 | 用[上游旧包](releases/1.6.1.md)在临时目录试装和升级。Installed and upgraded an actual 1.6.1 app in a temporary folder. | 未迁移真实账户资料或复用旧授权。No real user data or permission migration. |
| 简中、英文 / Languages | 打包资源探针验证语言顺序、回退、复数和协议。测试窗口四种语言组合均预览零点击，连续三轮只点击一次。All four combinations passed in controlled windows. | 完整VoiceOver走查、真实双语Gemini审批。Full VoiceOver and live Gemini approval flows remain untested. |
| Gemini 1.153.4.1690 | 前序[审批改动](https://github.com/dingjinhao-gif/gemini-approver/pull/11)只读观察过中文新建页。Earlier read-only observation of the Chinese new-chat screen. | 英文新建页标题仍是模拟样例。The English new-chat title is a fixture, pending live confirmation. |

请在更新Gemini或切换语言后先用预览核对。新增记录请写明日期、构建提交、系统、芯片、两个App各自的语言和测试方式。将模拟树、独立测试窗口、真实预览和真实审批分开记录。不要为补齐表格批准真实任务。

Preview again after any Gemini or language update. Include the date, build, system, chip and both languages when adding a result. Separate fixtures, test windows, live preview and actual approvals.
