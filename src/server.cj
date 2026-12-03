package lanchat

import std.collection.*
import std.env.*
import std.net.*
import std.sort.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*

class Session {
    let socket: TcpSocket
    let reader: LineReader
    var name = ""
    var ready = false
    let writeLock = Mutex()

    init(socket: TcpSocket) {
        this.socket = socket
        this.reader = LineReader(socket)
    }
}

public class Server {
    private let port: UInt16
    private let bindAddress: String
    private let accounts: AccountStore
    private let sessions = HashMap<String, Session>()
    private let stateLock = Mutex()

    public init(port: UInt16, accounts: AccountStore, bindAddress!: String = "0.0.0.0") {
        this.port = port
        this.bindAddress = bindAddress
        this.accounts = accounts
    }

    public func run(): Unit {
        accounts.load()
        let listener = TcpServerSocket(bindAt: IPSocketAddress(bindAddress, port))
        listener.bind()
        println("LAN Chat 正在监听 ${listener.localAddress}")
        getStdOut().flush()
        try {
            while (true) {
                let socket = listener.accept()
                spawn { => handleClient(socket) }
            }
        } finally {
            listener.close()
        }
    }

    private func handleClient(socket: TcpSocket): Unit {
        let session = Session(socket)
        try {
            socket.writeTimeout = Duration.second * 3
            var deadline = MonoTime.now() + Duration.second * 60
            while (let Some(line) <- session.reader.read(deadline)) {
                try {
                    if (dispatch(session, decode(line))) {
                        deadline = MonoTime.now() + Duration.second * 60
                    }
                } catch (error: ProtocolError) {
                    send(session, errMsg(ERR_PROTOCOL_ERROR, error.message))
                }
            }
        } catch (_: SocketException) {
            // The affected session is removed below.
        } catch (_: FrameError) {
            // Framing failures end the connection.
        } catch (error: Exception) {
            println("处理客户端连接时出错：${error.message}")
            deliver(session, errMsg(ERR_INTERNAL_ERROR, "服务器内部错误"))
        } finally {
            cleanup(session)
        }
    }

    private func dispatch(session: Session, msg: JsonObject): Bool {
        let typ = getStr(msg, "type")
        if (typ == MSG_LOGIN) {
            if (!session.name.isEmpty()) { throw ProtocolError("当前连接已登录") }
            handleLogin(session, msg)
            return true
        }
        if (typ == MSG_PING) {
            send(session, newMsg(MSG_PONG))
            return true
        }
        if (typ != MSG_WHO && typ != MSG_SEND_ROOM && typ != MSG_SEND_PRIVATE) {
            throw ProtocolError("未知消息类型")
        }
        let online = synchronized(stateLock) { session.ready && isCurrent(session) }
        if (!online) {
            send(session, errMsg(ERR_NOT_AUTHENTICATED, "请先登录"))
            return true
        }
        match (typ) {
            case value where value == MSG_WHO =>
                let users = synchronized(stateLock) {
                    if (!isCurrent(session)) { return false }
                    let names = ArrayList<String>()
                    for ((name, target) in sessions) {
                        if (target.ready) { names.add(name) }
                    }
                    names
                }
                sort(users)
                send(session, userListMsg(users))
            case value where value == MSG_SEND_ROOM =>
                if ((getOptStr(msg, "room") ?? DEFAULT_ROOM) != DEFAULT_ROOM) {
                    throw ProtocolError("未知公共频道")
                }
                let text = messageText(msg)
                let targets = synchronized(stateLock) {
                    if (!isCurrent(session)) { return false }
                    snapshot()
                }
                broadcast(targets, roomMsg(session.name, text))
            case _ =>
                let name = getStr(msg, "to")
                if (!validUsername(name)) { throw ProtocolError("无效的私信目标") }
                let text = messageText(msg)
                let target = synchronized(stateLock) {
                    if (!isCurrent(session)) { return false }
                    match (sessions.get(name)) {
                        case Some(peer) where peer.ready => Some(peer)
                        case _ => Option<Session>.None
                    }
                }
                if (let Some(peer) <- target) {
                    let event = privateMsg(session.name, name, text)
                    if (!refEq(peer, session)) { deliver(peer, event) }
                    send(session, event)
                } else {
                    send(session, errMsg(ERR_USER_OFFLINE, "对方当前离线"))
                }
        }
        return true
    }

    private func messageText(msg: JsonObject): String {
        let text = getStr(msg, "text")
        if (!validText(text)) { throw ProtocolError("消息须为 1–2000 个字符，不能全为空白或含无效控制字符") }
        return text
    }

    private func handleLogin(session: Session, msg: JsonObject): Unit {
        let name = getStr(msg, "username")
        let password = getStr(msg, "password")
        if (!accounts.verify(name, password)) {
            send(session, errMsg(ERR_BAD_CREDENTIALS, "账号或密码错误，或账号已禁用"))
            return
        }

        session.name = name
        let previous = synchronized(stateLock) {
            let old = sessions.get(name)
            sessions[name] = session
            old
        }
        if (let Some(old) <- previous) { old.socket.close() }
        send(session, loginOkMsg(name))
        let targets = synchronized(stateLock) {
            if (!isCurrent(session)) { return }
            session.ready = true
            snapshot()
        }
        broadcast(targets, systemMsg("${name} 已上线"))
    }

    // Call with stateLock held.
    private func isCurrent(session: Session): Bool {
        if (let Some(current) <- sessions.get(session.name)) {
            return refEq(current, session)
        }
        return false
    }

    // Call with stateLock held.
    private func snapshot(): ArrayList<Session> {
        let targets = ArrayList<Session>()
        for ((_, target) in sessions) {
            if (target.ready) { targets.add(target) }
        }
        return targets
    }

    private func send(session: Session, msg: JsonObject): Unit {
        synchronized(session.writeLock) {
            writeLine(session.socket, encode(msg))
        }
    }

    private func deliver(session: Session, msg: JsonObject): Unit {
        try {
            send(session, msg)
        } catch (_: SocketException) {
            session.socket.close()
        }
    }

    private func broadcast(targets: ArrayList<Session>, msg: JsonObject): Unit {
        for (target in targets) { deliver(target, msg) }
    }

    private func cleanup(session: Session): Unit {
        session.socket.close()
        let targets = synchronized(stateLock) {
            if (!isCurrent(session)) { return }
            sessions.remove(session.name)
            snapshot()
        }
        broadcast(targets, systemMsg("${session.name} 已下线"))
    }
}
