package lanchat

import std.env.*
import std.sync.*
import stdx.encoding.json.*

private func eventJson(event: ClientEvent): JsonObject {
    let obj = JsonObject()
    let kind = match (event) {
        case Login(name) => putStr(obj, "username", name); "login_ok"
        case Users(names) =>
            let users = JsonArray()
            for (name in names) { users.add(JsonString(name)) }
            obj.put("users", users)
            "users"
        case Message(peer, sender, body) =>
            putStr(obj, "conversation", peer)
            putStr(obj, "from", sender)
            putStr(obj, "text", body)
            "message"
        case Notice(message) => putStr(obj, "text", message); "notice"
        case Error(message) => putStr(obj, "message", message); "error"
        case Disconnected(message) => putStr(obj, "message", message); "disconnected"
    }
    putStr(obj, "event", kind)
    return obj
}

private class Bridge {
    private var client: ?Client = None
    private let outputLock = Mutex()
    private var attempt: Int64 = 0
    private var active = false

    // Call with outputLock held. Only the stdin loop changes the current client.
    private func emit(event: ClientEvent): Unit {
        let obj = eventJson(event)
        putInt(obj, "attempt", attempt)
        getStdOut().writeln(encode(obj))
        getStdOut().flush()
    }

    func stop(): Unit {
        synchronized(outputLock) { active = false }
        if (let Some(old) <- client) { old.stop() }
        client = None
    }

    func report(error: Exception): Unit {
        synchronized(outputLock) { emit(ClientEvent.Error(error.message)) }
    }

    func command(obj: JsonObject): Bool {
        match (getStr(obj, "cmd")) {
            case "quit" => return false
            case "disconnect" =>
                stop()
                synchronized(outputLock) { emit(ClientEvent.Disconnected("已断开连接")) }
            case "login" =>
                stop()
                let id = synchronized(outputLock) { attempt++; active = true; attempt }
                let host = getStr(obj, "host")
                let port = obj.get("port").getOrThrow().asInt().getValue()
                if (port < 1 || port > 65535) { throw ProtocolError("端口必须在 1–65535 之间") }
                let next = Client(host, UInt16(port), { event =>
                    synchronized(outputLock) {
                        if (active && attempt == id) { emit(event) }
                    }
                })
                client = Some(next)
                next.start(getStr(obj, "username"), getStr(obj, "password"))
            case "send" =>
                let session = client ?? throw ProtocolError("请先登录")
                session.sendMessage(getStr(obj, "conversation"), getStr(obj, "text"))
            case _ => throw ProtocolError("未知命令")
        }
        return true
    }
}

func runBridge(): Unit {
    let bridge = Bridge()
    let input = getStdIn()
    try {
        while (let Some(line) <- input.readln()) {
            try {
                if (!bridge.command(decode(line))) { break }
            } catch (error: Exception) { bridge.report(error) }
        }
    } finally {
        bridge.stop()
    }
}
