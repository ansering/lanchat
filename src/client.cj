package lanchat

import std.collection.*
import std.net.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*

let PUBLIC_CONVERSATION = ""

enum ClientEvent {
    Login(String) | Users(Array<String>) | Message(String, String, String) | Notice(String) | Error(String) | Disconnected(String)
}

class Client {
    private let host: String
    private let port: UInt16
    private let notify: (ClientEvent) -> Unit
    private let lock = Mutex()
    private let changed: Condition
    private var pending = ArrayList<JsonObject>()
    private var socket: Option<TcpSocket> = None
    private var stopped = false

    init(host: String, port: UInt16, notify: (ClientEvent) -> Unit) {
        this.host = host
        this.port = port
        this.notify = notify
        changed = synchronized(lock) { lock.condition() }
    }

    func start(username: String, password: String): Unit {
        spawn { => run(username, password) }
    }

    func stop(): Unit {
        if (let Some(connection) <- detach()) {
            spawn { => connection.close() }
        }
    }

    func sendMessage(conversation: String, text: String): Unit {
        let msg = if (conversation == PUBLIC_CONVERSATION) {
            newMsg(MSG_SEND_ROOM)
        } else {
            let dm = newMsg(MSG_SEND_PRIVATE)
            putStr(dm, "to", conversation)
            dm
        }
        putStr(msg, "text", text)
        enqueue(msg)
    }

    private func run(username: String, password: String): Unit {
        var failure = "无法连接服务器，请检查地址、端口和网络。"
        try {
            let connection = TcpSocket(host, port)
            let active = synchronized(lock) {
                if (stopped) { false } else { socket = Some(connection); true }
            }
            if (!active) {
                connection.close()
                return
            }
            connection.connect(timeout: Duration.second * 5)
            connection.writeTimeout = Duration.second * 3
            failure = "登录未完成，请重试。"

            let login = newMsg(MSG_LOGIN)
            putStr(login, "username", username)
            putStr(login, "password", password)
            writeLine(connection, encode(login))
            let reader = LineReader(connection)
            let line = reader.read(MonoTime.now() + Duration.second * 10) ??
                throw ProtocolError("登录连接已关闭")
            let response = decode(line)
            if (getStr(response, "type") == MSG_ERROR) {
                failure = getStr(response, "message")
                return
            }
            if (getStr(response, "type") != MSG_LOGIN_OK) { throw ProtocolError("无效登录响应") }
            let name = getStr(response, "username")
            failure = "连接已断开，请重新登录。"
            notify(ClientEvent.Login(name))

            enqueue(newMsg(MSG_WHO))
            spawn { => writeLoop(connection) }
            var deadline = MonoTime.now() + Duration.second * 60
            while (let Some(incoming) <- reader.read(deadline)) {
                let msg = decode(incoming)
                handle(name, msg)
                deadline = MonoTime.now() + Duration.second * 60
            }
        } catch (_: Exception) {
            // The current phase determines the error displayed by the UI.
        } finally {
            if (let Some(connection) <- detach()) { connection.close() }
            notify(ClientEvent.Disconnected(failure))
        }
    }

    private func handle(username: String, msg: JsonObject): Unit {
        match (getStr(msg, "type")) {
            case value where value == MSG_USER_LIST =>
                let users = msg.get("users").getOrThrow().asArray().getItems()
                let names = Array<String>(users.size, { i => users[i].asString().getValue() })
                notify(ClientEvent.Users(names))
            case value where value == MSG_MESSAGE =>
                let from = getStr(msg, "from")
                let conversation = if (getStr(msg, "scope") == SCOPE_ROOM) { PUBLIC_CONVERSATION }
                    else if (from == username) { getStr(msg, "to") }
                    else { from }
                notify(ClientEvent.Message(conversation, from, getStr(msg, "text")))
            case value where value == MSG_SYSTEM =>
                enqueue(newMsg(MSG_WHO))
                notify(ClientEvent.Notice(getStr(msg, "text")))
            case value where value == MSG_ERROR => notify(ClientEvent.Error(getStr(msg, "message")))
            case value where value == MSG_PONG => ()
            case _ => throw ProtocolError("服务器响应类型无效")
        }
    }

    private func enqueue(msg: JsonObject): Unit {
        synchronized(lock) {
            if (!stopped) {
                pending.add(msg)
                changed.notify()
            }
        }
    }

    private func detach(): Option<TcpSocket> {
        synchronized(lock) {
            let previous = socket
            socket = None
            stopped = true
            pending.clear()
            changed.notify()
            return previous
        }
    }

    private func writeLoop(connection: TcpSocket): Unit {
        var nextPing = MonoTime.now() + Duration.second * 15
        try {
            while (true) {
                let batch = synchronized(lock) {
                    var remaining = nextPing - MonoTime.now()
                    while (!stopped && pending.size == 0 && remaining > Duration.Zero) {
                        changed.wait(timeout: remaining)
                        remaining = nextPing - MonoTime.now()
                    }
                    if (stopped) { return }
                    let outgoing = pending
                    pending = ArrayList<JsonObject>()
                    outgoing
                }
                if (MonoTime.now() >= nextPing) {
                    writeLine(connection, encode(newMsg(MSG_PING)))
                    nextPing = MonoTime.now() + Duration.second * 15
                }
                for (msg in batch) { writeLine(connection, encode(msg)) }
            }
        } catch (_: Exception) {
            if (let Some(active) <- detach()) { active.close() }
        }
    }
}
