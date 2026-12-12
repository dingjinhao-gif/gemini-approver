# 私下反馈安全问题 / Security reports

**请勿在公开Issue、PR或讨论区发布可利用的细节。** 如果遇到意外点击或命令，先停止自动审批和中继，检查仍在运行的任务，再从菜单栏退出。用过命令行版时，在原目录运行`./stop.sh`。暂停审批无法停止中继。

1. 打开[上游安全页](https://github.com/dingjinhao-gif/gemini-approver/security)。若看到“Report a vulnerability”，请通过该入口私下提交。
2. 若入口不可用，请在上游只询问维护者如何私下联系。等双方确认渠道后，再发送具体情况。不要在公开留言中描述触发方式或上传附件。
3. 在私下报告中写明App和Gemini版本、macOS和芯片、授权情况、操作模式、预期与实际影响。使用虚构对话和测试目录，删去账户、路径、凭据、命令正文与输出。保留原始证据在自己设备上。

请注明问题是否发生在[1.6.1发布版](docs/releases/1.6.1.md)或[1.7.0候选版](docs/releases/1.7.0.md)。项目目前没有公布长期维护版本、旧版回补或固定响应时限。旧版中继会随App启动，升级前请先阅读[权限与数据说明](docs/zh-CN/privacy.md)。

## English

**Keep sensitive details out of public issues, pull requests and discussions.** For unexpected actions, stop approvals and relay intake separately, check active jobs and quit from the menu bar. If you started the CLI, run `./stop.sh` from its checkout too.

Use **Report a vulnerability** on the [upstream Security page](https://github.com/dingjinhao-gif/gemini-approver/security) if available. Otherwise ask a maintainer for a private contact channel without describing the problem publicly. Wait for that channel before sending details.

Privately include versions of both apps, macOS, chip, permissions, operating mode, expected behavior and impact. Use fake conversations and a temporary folder. Remove personal paths, credentials, command text and output. Keep original evidence on your device.

Identify the affected release or commit, including whether it is 1.6.1 or the 1.7.0 candidate. The project has no published long-term support, backport or response-time commitment. Review [permissions and data retention](docs/en/privacy.md) before sharing files.
