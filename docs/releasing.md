# GeminiApprover发布手册

[普通CI](../.github/workflows/macos.yml)在推送和拉取请求时运行隔离测试，构建临时签名的双架构安装包并检查安装结果。它只有仓库读取权限，也不需要Apple凭据。

[发布流程](../.github/workflows/release.yml)仅在`dingjinhao-gif/gemini-approver`新建受保护的`v*`标签时运行。默认生成**临时签名、未经公证的预发布草稿**。正式发布需要维护者提前选择`developer-id`模式。

## 首次接手仓库

- 检查[MIT许可](../LICENSE)、图标、安装背景及第三方素材的授权和署名。GitHub的About可填写“macOS menu bar app for reviewing and automating Gemini approval prompts, with an optional local command relay.”。建议Topics使用`macos`、`swift`、`swiftui`、`accessibility`、`menu-bar-app`。
- 在源仓库设置中确认私下报告入口可用，按实际渠道更新[安全反馈](../SECURITY.md)。不要把私密报告转贴到公开Issue。
- 旧版发布页如仍显示转义字符，维护者可以使用[1.6.1双语说明](releases/1.6.1.md)替换正文，保留旧标签和下载附件。确认页面顶部能直接看到中继随App启动的提醒。

## 1. 准备版本和说明

1. 在[VERSION](../VERSION)中写一行数字版本，例如`1.7.0`。App、安装包和发布校验共用它。对应标签是`v1.7.0`。
2. 在`docs/releases/1.7.0.md`写入两种语言的[发布说明](releases/1.7.0.md)，首行包含完整版本号。列出默认行为、权限、可能影响旧脚本的变化和升级步骤。
3. 更新根目录`README.txt`、`使用说明.txt`首行的完整版本号。检查`BRIDGE.en.md`和`BRIDGE.md`首行的主次版本，例如`1.7`。这些文件使用UTF-8。构建会把两份协议分别复制为App内`en.lproj/BRIDGE.md`和`zh-Hans.lproj/BRIDGE.md`。
4. 检查[英文首页](../README.md)、[中文首页](../README.zh-CN.md)、[变更记录](../CHANGELOG.md)和[兼容性记录](compatibility.md)。公开发布后，把下载入口和默认行为都指向已发布版本，保留旧版升级提示。
5. 新增Swift文件时，检查[源码清单](../scripts/swift-sources.sh)，让对应测试和实际程序编译相同的模块。

## 2. 在本机验证候选包

在仓库根目录运行以下命令。需要macOS开发工具和Python 3。离线发布演练还需要`jq`，缺少它时本地跳过该演练，CI会报错。

```bash
version=$(cat VERSION)
bash scripts/check-release.sh "v$version"
bash tests/run.sh
./build.sh
GEMINI_APPROVER_SIGN_IDENTITY=- ./build-dmg.sh --no-install
bash tests/verify-package.sh "GeminiApprover-$version.dmg"
```

[离线发布演练](../tests/check-release.sh)用虚构的提交和附件模拟发布，检查未保护标签、标签移动、重复版本、附件损坏、测试草稿和正式发布。它还用临时目录中的替身模拟签名和公证，检查签名身份不符、公证拒绝或超时、钥匙串恢复失败时能否停止发布。整个过程不连接GitHub或Apple，也不操作本机钥匙串。

包检查只读挂载镜像，核对Finder布局、三份安装文档、语言资源、可执行文件、签名和部署目标，并在临时目录试装。默认通过修改测试副本的版本号模拟一次升级。手头有可信的旧版安装包时，可把它作为第二个参数，替换模拟升级步骤。

```bash
bash tests/verify-package.sh GeminiApprover-1.7.0.dmg "$HOME/Downloads/GeminiApprover-1.6.1.dmg"
```

旧包需要包含签名有效的`GeminiApprover.app`。检查只安装到临时目录，不启动旧App。发布前请另行记录Intel及Apple Silicon实机启动、系统授权、双语切换、Gemini预览、旧中继队列审阅和停止行为。没有实际验证过的系统或功能请在发布说明中注明。

## 3. 配置源仓库

- 为`v*`标签建立启用中的保护规则，限制谁能创建、移动和删除发布标签。创建名为`release`的GitHub Actions环境，限制为受保护的发布标签，并设置发布审核人。
- 只在已合并到默认分支的提交上创建新标签。工作流检查提交祖先、版本和发布说明后，重新运行回归测试。fork、未保护标签和拉取请求均不会触发发布任务。
- 在`release`环境设置变量`RELEASE_MODE`。留空或`test`只创建预发布草稿。`developer-id`会在核验通过后公开发布。其他值会导致流程失败。正式模式凭据不全时也会失败，不会切换到临时签名。
- 仅在正式模式下向该环境提供以下Secrets。不要把证书、密码、钥匙串或私钥放入仓库。使用GitHub托管的临时macOS运行器。

| Secret | 填写内容 |
| --- | --- |
| `APPLE_CERTIFICATE_P12_BASE64` | 含私钥的Developer ID Application证书P12文件的Base64文本 |
| `APPLE_CERTIFICATE_PASSWORD` | P12导出密码 |
| `APPLE_SIGN_IDENTITY` | 完整签名身份，如`Developer ID Application: Example Company (ABCDEFGHIJ)` |
| `APPLE_TEAM_ID` | 与证书一致的Apple团队ID |
| `APPLE_ID` | 用于公证的Apple账户 |
| `APPLE_APP_PASSWORD` | 为公证生成的App专用密码 |

[签名脚本](../scripts/sign-release.sh)仅允许[GitHub托管的macOS运行器](https://docs.github.com/en/actions/reference/workflows-and-actions/variables)执行。它保存当前钥匙串搜索列表，加入临时钥匙串并导入证书。确认签名身份有效且与`APPLE_SIGN_IDENTITY`一致后，脚本为App和axtool启用强化运行时和时间戳，签署DMG，再提交公证。脚本退出时删除临时钥匙串和证书文件，恢复并核对原搜索列表。清理或恢复失败会阻止发布。

提交成功后，Actions日志会显示Apple公证提交ID。脚本最多等待35分钟。只有等待命令成功、Apple返回`Accepted`、公证票据装订和核验通过后，工作流才会继续。遇到`Invalid`或超时，请记录提交ID，使用`xcrun notarytool info`查询处理进度，或用`xcrun notarytool log`查看拒绝原因。`Unknown`表示脚本未取得可识别的状态。等待超时后，Apple可能仍在处理原请求。可参考[GitHub的证书导入说明](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)及[Apple的公证流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)。

## 4. 检查发布结果

标签创建后，工作流对最终DMG执行包检查，再计算`SHA256SUMS`。[发布脚本](../scripts/publish-release.sh)通过完整标签名（如`refs/tags/v1.7.0`）查询远端提交，确认远端标签和本地`HEAD`都指向触发工作流的提交。已有同名发布或草稿时，脚本会停止，保留原有内容。

脚本先[创建草稿](https://cli.github.com/manual/gh_release_create)，读回标题和正文，再下载DMG与校验文件，逐字节比较两份附件并复算摘要。正式版公开前会再次核对标签指向。若标签已移动，脚本会停止并保留草稿。公开后再核验一次标签、发布信息和附件。

- 测试版应保留为草稿。若要为同一标签改发正式版，先人工核实并移除测试草稿，再配置正式模式并重新运行原标签工作流。
- 发布前失败时，检查Actions日志、标签指向和保留的草稿。公开后核验失败时，先核查已公开附件并通知维护者，工作流不会自动删除或覆盖发布记录。
- 下载用户可将两份附件保存在同一目录，执行`shasum -a 256 -c SHA256SUMS`核对内容。正式版还可以运行`xcrun stapler validate GeminiApprover-1.7.0.dmg`检查公证票据。
