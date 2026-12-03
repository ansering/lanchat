package lanchat

import std.collection.*
import std.net.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*

/* 客户端请求 */
public let MSG_LOGIN = "login"
public let MSG_WHO = "who"
public let MSG_SEND_ROOM = "send_room"
public let MSG_SEND_PRIVATE = "send_private"
public let MSG_PING = "ping"

/* 服务端响应或事件 */
public let MSG_LOGIN_OK = "login_ok"
public let MSG_MESSAGE = "message"
public let MSG_USER_LIST = "user_list"
public let MSG_SYSTEM = "system"
public let MSG_ERROR = "error"
public let MSG_PONG = "pong"

public let SCOPE_ROOM = "room"
public let SCOPE_PRIVATE = "private"
public let DEFAULT_ROOM = "general"

public let ERR_NOT_AUTHENTICATED = 1001
public let ERR_BAD_CREDENTIALS = 1003
public let ERR_USER_OFFLINE = 1005
public let ERR_PROTOCOL_ERROR = 1006
public let ERR_INTERNAL_ERROR = 1099

public let MAX_LINE_SIZE = 64 * 1024  /* UTF-8 字节数，不含 LF */
public let MAX_TEXT_LEN = 2000        /* Unicode 字符数 */
public let MIN_USER_LEN = 3
public let MAX_USER_LEN = 16
public let MIN_PASS_LEN = 6
public let MAX_PASS_LEN = 64

public class ProtocolError <: Exception {
    public init(message: String) { super(message) }
}

public class FrameError <: Exception {
    public init(message: String) { super(message) }
}

public func validUsername(s: String): Bool {
    let bytes = s.toArray()
    if (bytes.size < MIN_USER_LEN || bytes.size > MAX_USER_LEN) { return false }
    for (b in bytes) {
        if (!(b >= 65 && b <= 90 || b >= 97 && b <= 122 || b >= 48 && b <= 57 || b == 95)) {
            return false
        }
    }
    return true
}

private func runeCount(s: String): Int64 {
    var count = 0
    for (_ in s.runes()) { count++ }
    return count
}

public func validPassword(s: String): Bool {
    let count = runeCount(s)
    return count >= MIN_PASS_LEN && count <= MAX_PASS_LEN
}

public func validText(s: String): Bool {
    for (r in s.runes()) {
        if (r < r' ' && r != r'\n' && r != r'\r' && r != r'\t') { return false }
    }
    return !s.trim().isEmpty() && runeCount(s) <= MAX_TEXT_LEN
}

public func encode(obj: JsonObject): String { return obj.toString() }

public func decode(line: String): JsonObject {
    try {
        return JsonValue.fromStr(line).asObject()
    } catch (_: Exception) {
        throw ProtocolError("无效 JSON 对象")
    }
}

public func newMsg(typ: String): JsonObject {
    let obj = JsonObject()
    putStr(obj, "type", typ)
    return obj
}

public func putStr(o: JsonObject, key: String, value: String): Unit {
    o.put(key, JsonString(value))
}

public func putInt(o: JsonObject, key: String, value: Int64): Unit {
    o.put(key, JsonInt(value))
}

public func putStrArray(o: JsonObject, key: String, values: ArrayList<String>): Unit {
    let array = JsonArray()
    for (value in values) { array.add(JsonString(value)) }
    o.put(key, array)
}

public func getStr(o: JsonObject, key: String): String {
    return getOptStr(o, key) ?? throw ProtocolError("缺少字段 ${key}")
}

public func getOptStr(o: JsonObject, key: String): Option<String> {
    match (o.get(key)) {
        case None => return None
        case Some(value) =>
            try {
                return Some(value.asString().getValue())
            } catch (_: Exception) {
                throw ProtocolError("字段 ${key} 必须是字符串")
            }
    }
}

func strictUtf8(bytes: Array<Byte>): String {
    try {
        return String.fromUtf8(bytes)
    } catch (_: IllegalArgumentException) {
        throw FrameError("无效 UTF-8")
    }
}

/* Each reader owns its chunk and keeps any bytes following a complete frame. */
public class LineReader {
    private let socket: TcpSocket
    private let pending = ArrayList<Byte>()
    private let chunk = Array<Byte>(4096, repeat: 0)
    private var position = 0
    private var limit = 0

    public init(socket: TcpSocket) { this.socket = socket }

    public func read(deadline: MonoTime): Option<String> {
        var remaining = deadline - MonoTime.now()
        while (remaining > Duration.Zero) {
            if (position == limit) {
                socket.readTimeout = remaining
                limit = socket.read(chunk)
                position = 0
                if (limit == 0) { return None }
            }
            while (position < limit) {
                let b = chunk[position]
                position++
                if (b == 10) {
                    let hasCR = pending.size > 0 && pending[pending.size - 1] == 13
                    let size = if (hasCR) { pending.size - 1 } else { pending.size }
                    let bytes = Array<Byte>(size, { i => pending[i] })
                    pending.clear()
                    if (size > 0) { return Some(strictUtf8(bytes)) }
                    break
                }
                if (pending.size >= MAX_LINE_SIZE && (pending.size > MAX_LINE_SIZE || b != 13)) {
                    throw FrameError("消息帧超过 64 KiB")
                }
                pending.add(b)
            }
            remaining = deadline - MonoTime.now()
        }
        throw FrameError("连接读取超时")
    }
}

public func writeLine(sock: TcpSocket, text: String): Unit {
    let bytes = text.toArray()
    if (bytes.size > MAX_LINE_SIZE) { throw FrameError("消息帧超过 64 KiB") }
    sock.write((text + "\n").toArray())
}

public func nowSeconds(): Int64 { return DateTime.now().toUnixTimeStamp().toSeconds() }

public func loginOkMsg(username: String): JsonObject {
    let obj = newMsg(MSG_LOGIN_OK)
    putStr(obj, "username", username)
    putStr(obj, "room", DEFAULT_ROOM)
    return obj
}

public func userListMsg(users: ArrayList<String>): JsonObject {
    let obj = newMsg(MSG_USER_LIST)
    putStr(obj, "room", DEFAULT_ROOM)
    putStrArray(obj, "users", users)
    return obj
}

public func errMsg(code: Int64, message: String): JsonObject {
    let obj = newMsg(MSG_ERROR)
    putInt(obj, "code", code)
    putStr(obj, "message", message)
    return obj
}

public func systemMsg(text: String): JsonObject {
    let obj = newMsg(MSG_SYSTEM)
    putStr(obj, "text", text)
    putInt(obj, "ts", nowSeconds())
    return obj
}

private func chatMsg(scope: String, from: String, text: String): JsonObject {
    let obj = newMsg(MSG_MESSAGE)
    putStr(obj, "scope", scope)
    putStr(obj, "from", from)
    putStr(obj, "text", text)
    putInt(obj, "ts", nowSeconds())
    return obj
}

public func roomMsg(from: String, text: String): JsonObject {
    let obj = chatMsg(SCOPE_ROOM, from, text)
    putStr(obj, "room", DEFAULT_ROOM)
    return obj
}

public func privateMsg(from: String, to: String, text: String): JsonObject {
    let obj = chatMsg(SCOPE_PRIVATE, from, text)
    putStr(obj, "to", to)
    return obj
}
