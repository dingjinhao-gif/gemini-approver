# 在临时目录试用命令中继

[English](README.en.md) · [完整协议](../BRIDGE.md)

这个示例用项目里的`BridgeWatcher`运行一次只读的`pwd`命令，打印它收到的请求和对应回执。你只需要一台装有Swift编译器的Mac。无需启动App、开启本机中继或授予辅助功能权限。

在仓库根目录运行以下命令。

```bash
bash examples/run.sh
```

## 怎样判断成功

终端会先显示请求文件名和JSON，再显示回执文件名和JSON。最后一行应为`Verified pwd in a temporary directory.`，进程退出码为0。

[请求样本](pwd.request.json)和[回执样本](pwd.receipt.json)展示一对可对照的静态数据。假设请求文件名是`pwd.request.json`，请求ID就是`pwd`，回执名是`pwd.582ea6b1-841d-4bb8-a5cd-25e37def953c.receipt.json`。在macOS上，`/tmp`通常指向`/private/tmp`，所以样本中的`stdout`显示物理路径。

实际运行时，程序会生成两个新的UUID和一个临时工作目录。每次看到的ID、路径和耗时都会不同。脚本会自动检查以下步骤。

1. 在临时目录启动独立的中继实例。程序只允许示例命令`pwd`。
2. 写入`inbox/<ID>.tmp`，完成后在同一目录改名为`<ID>.request.json`。
3. 最多等待10秒，读取`outbox/<ID>.<submission_id>.receipt.json`，核对`request_id`和`submission_id`。两个编号都需要一致。
4. 检查`status`为`success`、`exit_code`为0、`timed_out`为`false`，以及`stdout`与临时工作目录相符。同时核对`done/`中已有归档。任何一步失败，程序都会报错并以非零状态退出。

程序在退出时清理这次生成的临时文件。它不会读写`~/gemini-bridge/`、修改你的偏好或接触真实任务。可以在[示例源码](BridgeExample.swift)中查看完整过程。

## 接入自己的客户端时

每次提交都换用新的编号。检查回执时以`status`为准，命令超时后也可能返回退出码0。如果没有收到回执，先核对命令是否已经产生效果。自动重试可能导致同一操作重复执行。
