# 基于仓颉语言的局域网通信软件

LAN Chat 是面向 Windows x64 的课程设计。仓颉服务端负责验证账号和转发消息，仓颉客户端负责 TCP 连接、收发和心跳。Rust 桌面窗口通过本机管道驱动仓颉客户端。登录后可在 `# general` 群聊，也可选择联系人发送私信。

## 构建与验证

在 Windows x64 项目根目录打开 PowerShell。准备 Node.js、MinGW-w64（`gcc`、`windres` 在 PATH 中）和 Rust 1.96 Windows GNU 工具链（`rustup toolchain install 1.96-x86_64-pc-windows-gnu`）。仓颉 Windows x64 SDK 1.1.3 默认放在 `target/windows-sdk-1.1.3/cangjie`，stdx 1.1.3.1 动态库放在 `local-libs/windows_x86_64_cjnative/dynamic/stdx`。SDK 在其他目录时，可将其根目录作为构建脚本的第一个参数。
v
```powershell
node .\scripts\build-windows.mjs
node .\tests\windows_smoke.mjs
```

发布目录为 `target\windows-local\release\bin\`。同时会在 `target\windows-local\lanchat-client.exe` 生成**单文件独立客户端**（内嵌了仓颉客户端桥与全部运行库 DLL，可直接单独复制给其他 Windows 电脑双击运行）。验收脚本在临时工作目录创建测试账号，并使用只有 Windows 系统目录的 PATH 运行程序。

## 启动服务端

在同一个工作目录管理账号和启动服务端。账号保存于该目录的 `data\accounts.json`，服务端在启动时读取。修改账号前请先用 Ctrl+C 停服。

```powershell
$main = ".\target\windows-local\release\bin\main.exe"
& $main account add alice
& $main account add bob
& $main account list
& $main server 9000
```

`add` 和 `reset` 可交互输入密码（终端会回显），也可在用户名后传入密码。新账号使用独立盐值和 SHA-256。旧版 PBKDF2 账号首次登录前，使用 `account reset <用户名>` 设置新密码，原启用状态会保留。

```powershell
& $main account reset alice
& $main account disable bob
& $main account enable bob
```

## 打开聊天窗口

双击发布目录中的 `lanchat-ui.exe`，或在另一个 PowerShell 中运行以下任一命令。

```powershell
.\target\windows-local\release\bin\main.exe client 127.0.0.1 9000
.\target\windows-local\release\bin\lanchat-ui.exe 127.0.0.1 9000
```

同机演示使用默认地址 `127.0.0.1:9000`。跨电脑使用时，客户端填写服务端的局域网 IPv4 地址，并允许该端口的局域网入站连接。仅在本机演示时可用 `main.exe server 9000 127.0.0.1` 限制监听地址。聊天时 Enter 发送，Shift+Enter 换行。历史和未读计数保存在当前登录会话内。

模块说明和验收步骤见 [开发方案](docs/DEVELOPMENT_PLAN.md) 与 [阶段验收](docs/STAGE_ACCEPTANCE.md)。
