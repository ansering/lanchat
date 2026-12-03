package lanchat

import std.convert.*
import std.env.*
import std.fs.*
import std.process.*

public let DEFAULT_PORT: UInt16 = 9000
public let ACCOUNT_FILE = "data/accounts.json"

main(args: Array<String>): Int64 {
    try {
        if (args.size == 0) { return usage() }
        match (args[0]) {
            case "server" where args.size <= 3 =>
                let address = if (args.size == 3) { args[2] } else { "0.0.0.0" }
                let port = if (args.size > 1) { parsePort(args[1]) } else { DEFAULT_PORT }
                Server(port, AccountStore(ACCOUNT_FILE), bindAddress: address).run()
            case "client" where args.size <= 3 => launchDesktop(args[1..])
            case "bridge" where args.size == 1 => runBridge()
            case "account" => return accountMain(args)
            case _ => return usage()
        }
        return 0
    } catch (error: Exception) {
        getStdErr().writeln(error.message)
        return 1
    }
}

func launchDesktop(args: Array<String>): Unit {
    let name = "lanchat-ui.exe"
    for (path in [Path(getCommand()).parent.join(name), Path("target/windows-local/release/bin").join(name),
        getWorkingDirectory().join(name)]) {
        if (exists(path)) {
            launch(path.toString(), args)
            return
        }
    }
    throw Exception("找不到 lanchat-ui.exe，请运行 Windows 构建脚本")
}

func accountMain(args: Array<String>): Int64 {
    if (args.size < 2) { return usage() }
    let store = AccountStore(ACCOUNT_FILE)
    match (args[1]) {
        case "list" where args.size == 2 => store.load(); store.list()
        case action where (action == "enable" || action == "disable") && args.size == 3 =>
            store.load()
            store.setEnabled(args[2], action == "enable")
        case action where (action == "reset" || action == "add") && (args.size == 3 || args.size == 4) =>
            let password = if (args.size == 4) { args[3] } else {
                getStdOut().write("请输入密码：")
                getStdOut().flush()
                getStdIn().readln() ?? throw Exception("未读取到密码")
            }
            if (action == "add") { store.add(args[2], password) } else {
                store.load()
                store.reset(args[2], password)
            }
        case _ => return usage()
    }
    return 0
}

func parsePort(text: String): UInt16 {
    let port = UInt16.tryParse(text) ?? throw Exception("端口必须在 1–65535 之间")
    if (port == 0) { throw Exception("端口必须在 1–65535 之间") }
    return port
}

func usage(): Int64 {
    println("main.exe server [port [bind-ip]]")
    println("main.exe client [server-ip] [port]")
    println("main.exe bridge")
    println("main.exe account list | enable|disable <username> | add|reset <username> [password]")
    return 1
}
