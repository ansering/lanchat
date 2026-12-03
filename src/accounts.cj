package lanchat

import std.collection.*
import std.fs.*
import std.random.*
import std.sort.*
import stdx.encoding.base64.*
import stdx.encoding.json.*

private let KDF = "sha256-salted"

// Keep complete records so resetting one legacy password preserves the other accounts.
public class AccountStore {
    private let path: String
    private let records = HashMap<String, JsonObject>()

    public init(path: String) { this.path = path }

    public func load(): Unit {
        if (!exists(path)) { throw Exception("请先使用 account add 创建账号") }
        let root = decode(strictUtf8(File.readFrom(path)))
        for (item in root.get("accounts").getOrThrow().asArray().getItems()) {
            let record = item.asObject()
            records[getStr(record, "username")] = record
        }
    }

    public func add(name: String, password: String): Unit {
        if (!validUsername(name)) { throw Exception("用户名须为 3–16 位字母、数字或下划线") }
        if (exists(path)) { load() }
        if (records.contains(name)) { throw Exception("账号已存在") }
        writePassword(name, password, true)
    }

    public func reset(name: String, password: String): Unit {
        writePassword(name, password, isEnabled(find(name)))
    }

    private func writePassword(name: String, password: String, enabled: Bool): Unit {
        if (!validPassword(password)) { throw Exception("密码须为 6–64 个字符") }
        let record = JsonObject()
        putStr(record, "username", name)
        record.put("enabled", JsonBool(enabled))
        let salt = Array<Byte>(16, repeat: 0)
        Random().nextBytes(salt)
        putStr(record, "kdf", KDF)
        putStr(record, "salt", toBase64String(salt))
        putStr(record, "verifier", verifier(salt, password))
        records[name] = record
        save()
    }

    private func verifier(salt: Array<Byte>, password: String): String {
        return toBase64String(sha256(salt.concat(password.toArray())))
    }

    public func setEnabled(name: String, enabled: Bool): Unit {
        find(name).put("enabled", JsonBool(enabled))
        save()
    }

    public func list(): Unit {
        let names = ArrayList<String>(records.keys())
        sort(names)
        for (name in names) {
            let status = if (isEnabled(records[name])) { "enabled" } else { "disabled" }
            println("${name} ${status}")
        }
    }

    private func isEnabled(record: JsonObject): Bool {
        return record.get("enabled").getOrThrow().asBool().getValue()
    }

    public func verify(name: String, password: String): Bool {
        if (!validUsername(name) || !validPassword(password)) { return false }
        let record = records.get(name) ?? return false
        if (!isEnabled(record) || getStr(record, "kdf") != KDF) { return false }
        let salt = fromBase64String(getStr(record, "salt")).getOrThrow()
        return verifier(salt, password) == getStr(record, "verifier")
    }

    private func find(name: String): JsonObject {
        return records.get(name) ?? throw Exception("账号不存在")
    }

    private func save(): Unit {
        let entries = JsonArray()
        for ((_, record) in records) { entries.add(record) }
        let root = JsonObject()
        root.put("accounts", entries)
        let directory = Path(path).parent
        if (!exists(directory)) { Directory.create(directory) }
        File.writeTo(path, root.toString().toArray())
    }
}
