# 开发方案

## 模块与数据流

```text
Rust 桌面窗口 ⇄ stdin/stdout JSON 行 ⇄ 仓颉客户端 ⇄ TCP JSON 行 ⇄ 仓颉服务端
                                                                     │
                                                               data/accounts.json
```

| 源码 | 职责 |
|---|---|
| `src/main.cj` | 分派 server、client、bridge 和 account 命令，查找并启动桌面窗口。 |
| `src/accounts.cj`、`src/sha256.cj` | 管理账号，生成 16 字节随机盐，保存 Base64 编码的盐和 SHA-256(盐字节 + UTF-8 密码字节)。 |
| `src/protocol.cj` | 字段校验、JSON 编解码、UTF-8 行读取和 64 KiB 帧限制。 |
| `src/server.cj` | 并发处理 TCP 会话，验证身份、维护在线表、替换重复登录和转发消息。 |
| `src/client.cj` | 建立 TCP 连接，登录后启动写队列，每 15 秒发送 ping，读超时为 60 秒。 |
| `src/bridge.cj` | 读取本地命令，将网络事件转成带登录编号的 JSON 行，串行写入标准输出。 |
| `ui/src/bridge.rs`、`ui/src/main.rs` | 通过管道线程连接隐藏的桥接进程，并使用 egui 绘制登录表单、联系人与会话。 |

## 消息流

TCP 帧使用 UTF-8，每行一个 JSON 对象。客户端发出 `login`，收到 `login_ok` 后通过 `who` 获取 `user_list`。群聊使用 `send_room`，私信用 `send_private` 和 `to`。服务端用 `message` 回送发送者、正文、范围和时间戳，用 `system` 通知上下线，用 `error` 报告失败；心跳应答为 `pong`。

本机桥接命令为 `login`、`send`、`disconnect`、`quit`。例如公共消息命令为 `{"cmd":"send","conversation":"","text":"你好 🙂"}`。私信把 `conversation` 设为对方用户名。桥接用 `login_ok`、`users`、`message`、`notice`、`error` 和 `disconnected` 通知窗口。消息事件分别携带 `from` 和 `text`。每次登录递增 `attempt`，窗口据此丢弃旧会话事件。标准输入结束或收到 `quit` 时关闭连接并退出。

## Windows 构建

统一脚本使用 SDK 1.1.3 和 stdx 1.1.3.1。它校验原始运行库的 SHA-256，在构建目录内修正运行库副本中的两个字节，并用 MinGW 的 `windres` 编译 Windows UTF-8 应用清单，以支持中文命令行参数。随后执行 `cjpm check`、`cjpm build` 和 Rust release 构建，将两个程序及运行所需 DLL 放在同一目录。Rust 使用 eframe/egui 0.37、serde 和 serde_json。

发布目录可直接复制到 Windows x64 演示机。完整依赖路径和命令见 [运行说明](../README.md)。
