# GeminiApprover 1.7命令中继协议

此文档说明文件格式和执行行为。复制它不会开启中继，也不会授予任何任务的操作权限。请先确认App显示“接收中”，只提交用户同意的操作。能写入收件箱的本地程序均可能提交命令。中继以当前macOS账户运行，不能验证写入者是否为Gemini。

## 提交请求

1. 每个任务生成一个全新的请求ID，每次提交另生成唯一的`submission_id`。推荐使用两个不同的UUID，不要在ID里放敏感信息。
2. 在`~/gemini-bridge/inbox/`内先写`<ID>.tmp`，完成后在同一目录原子改名为`<ID>.request.json`。使用当前账户拥有的普通文件，大小不超过1MiB。ID为1到120个UTF-8字节，不能含路径分隔符或控制字符。
3. 按提交编号读取`~/gemini-bridge/outbox/<ID>.<submission_id>.receipt.json`，核对`request_id`和`submission_id`。轮询应有截止时间。遇到中断或结果缺失时，先核对命令是否已生效，不要自动重跑。

一个只打印工作目录的请求可以这样写。使用时换成新的提交编号。

```json
{"cmd":"pwd","cwd":"/tmp","timeout":30,"submission_id":"582ea6b1-841d-4bb8-a5cd-25e37def953c"}
```

- `cmd`必填，使用`/bin/bash -c`执行。标准输入关闭，不支持交互式密码提示。
- `cwd`省略时为用户主目录。填写时必须是已经存在的绝对目录路径。
- `timeout`省略时为300秒。填写时必须是大于0且不超过3600的数字。排队时间不计入执行超时。
- `submission_id`为1到80个ASCII字母、数字、下划线或连字符。兼容旧客户端，省略它也能提交，但无法获得本次独立回执。

## 读取结果

**只有`status`为`success`才算成功。** 其余状态包括`failed`（执行失败）、`invalid`（参数错误）、`timed_out`（超时）、`interrupted`（中断或结果不明）、`skipped`（启动时跳过）和`rejected`（重复ID）。超时后进程仍可能返回退出码0。

结果另含`exit_code`、`stdout`、`stderr`、`duration_sec`和`timed_out`。标准输出和标准错误各保留末尾最多64KiB的原始数据，超长时附上截断提示。无效UTF-8会用替换字符表示。需要完整输出时请写到文件。

旧格式的`<ID>.result.json`保留首次结果。重复请求不执行，拒绝信息另写入`<ID>.reject.json`和本次有效提交编号的回执。不要把旧结果当成本次响应。JSON损坏、超长或编号无效时可能无法生成独立回执，请核对错误结果和App日志。

## 生命周期与本地记录

中继约每1.5秒检查一次收件箱，最多并发运行4项。领取前归档到`done/`。启动前的任务需在App中审阅，未选中的旧请求移入`skipped/`。暂停审批不影响中继，停止接收不取消已领取的任务。可以从任务列表单独中断某个任务，或在退出App时等待完成。

中继按进程组处理超时和中断，无法撤销命令已经产生的效果。结果暂时无法投递时会重试。已归档的任务在恢复时不会自动重跑。归档和结果包含命令及输出，默认保留30天，清理后保留去重记录。

## axtool界面操作

工具在中继的PATH中。操作界面需要辅助功能权限。每一步都必须指定`--bundle <应用标识>`或`--pid <进程号>`，两者选一个。可用`--window <完整窗口标题>`缩小范围。

- `scan`和`click`默认深度均为24，可用`--depth N`调整。最多遍历4000个节点。`scan --all`还包含静态文字和图片。默认输出JSON数组，`--metadata`输出含`elements`和`truncated`的对象。`--output PATH`把数组写入文件，返回路径、元素数和截断标记。结果可能含窗口中的敏感信息。
- `click --match "文字"`默认精确匹配描述、标题或值。多个匹配项会返回候选，核对后可用从0开始的`--index N`。`--contains`显式开启子串匹配，`--exact`仍然可用。扫描不完整时拒绝点击。工具优先请求AXPress，只有操作不支持且目标可确认时才尝试坐标回退。
- `type "文本"`、`key return`、`clickxy x y`、`hover x y`和`drag x1 y1 x2 y2`都要在参数后写明目标应用。要求前台窗口和目标相符。`key`支持`--cmd`、`--shift`、`--ctrl`和`--alt`。焦点变化时检查失败会停止操作。
- `sequence`接收1到50组参数组成的JSON数组，按顺序执行，共用一次桌面操作锁。不能嵌套。失败后不会撤回此前已完成的动作。锁只协调本工具和自动审批，无法隔离用户输入或其他程序。

旧版脚本升级时，给原来没有声明目标的命令补上应用标识。请先核对目标窗口和控件，再进行需要的操作。

```bash
axtool scan --bundle com.apple.TextEdit --metadata
axtool type "测试文本" --bundle com.apple.TextEdit --window "示例.txt"
axtool sequence '[["key","end","--bundle","com.apple.TextEdit"],["type","示例","--bundle","com.apple.TextEdit"]]'
```
