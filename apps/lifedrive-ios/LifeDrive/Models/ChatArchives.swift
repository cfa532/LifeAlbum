import CommonCrypto
import CryptoKit
import Foundation

/// A chat app whose history can be backed up from a computer into the backup
/// area. The raw value is the persisted folder name, never a localized label.
enum ChatApp: String, CaseIterable, Identifiable {
    case wechat = "WeChat"
    case line = "LINE"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .wechat: return L("WeChat")
        case .line: return L("LINE")
        }
    }


}

/// Confirmed shared intent only; an unavailable node never overwrites it.
enum ChatBackupCache {
    static func enabled(scope: String, app: String) -> Bool? {
        UserDefaults.standard.object(forKey: "lifedrive.chat-control.\(scope).\(app)") as? Bool
    }
    static func save(_ enabled: Bool, scope: String, app: String) {
        UserDefaults.standard.set(enabled, forKey: "lifedrive.chat-control.\(scope).\(app)")
    }
}

/// One backed-up account of a chat app: `/<device>/<App>/<account>/`
/// (docs/LIFEDRIVE_WECHAT_INGESTER.md §8a).
struct ChatArchive: Identifiable, Hashable {
    let path: String
    let keyFile: DriveObject
    let index: DriveObject
    var id: String { path }
}

/// One conversation as listed in an archive's index.
struct ChatSummary: Identifiable, Hashable {
    let id: String
    let name: String
    let isRoom: Bool
    let lastTime: Date?
    let lastPreview: String
    let messageCount: Int
    /// Month files that exist, newest first.
    let months: [String]
    let archive: ChatArchive
    let avatar: Data?
    var ownerAvatar: Data? = nil
    var senderAvatars: [String: Data] = [:]

    func avatar(for message: ChatMessage) -> Data? {
        if message.fromMe { return ownerAvatar }
        return senderAvatars[message.senderID] ?? (isRoom ? nil : avatar)
    }

    var uniqueID: String { archive.path + "/" + id }
}

struct ChatMessage: Identifiable, Hashable {
    let id: Int
    let time: Date?
    let fromMe: Bool
    let sender: String
    let type: Int
    let subType: Int
    let text: String
    var senderID: String = ""

    /// What the bubble shows. Message bodies the ingester keeps as raw XML
    /// (calls, locations, contact cards) are named rather than shown.
    var displayText: String {
        switch type {
        case 1: return text
        case 3: return L("[Photo]")
        case 34: return L("[Voice message]")
        case 43: return L("[Video]")
        case 47: return L("[Sticker]")
        case 49: return text.isEmpty ? L("[Shared item]") : text
        case 50: return L("[Call]")
        case 48: return L("[Location]")
        case 42: return L("[Contact card]")
        default: return text.isEmpty ? L("[Message]") : text
        }
    }
}

enum ChatArchives {
    /// Every `/<device>/<App>/<account>/` that has both key.json and index.json.enc.
    static func archives(for app: ChatApp, in objects: [DriveObject]) -> [ChatArchive] {
        var keys: [String: DriveObject] = [:], indexes: [String: DriveObject] = [:]
        for object in objects where !object.isFolder {
            let parts = object.path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 5, parts[0].isEmpty, parts[2] == app.rawValue else { continue }
            switch parts[4] {
            case "key.json": keys[object.parentPath] = object
            case "index.json.enc": indexes[object.parentPath] = object
            default: break
            }
        }
        return indexes.compactMap { path, index in
            keys[path].map { ChatArchive(path: path, keyFile: $0, index: index) }
        }.sorted { $0.path < $1.path }
    }

    static func read(_ object: DriveObject, with client: DriveClient) async throws -> Data {
        var data = Data()
        while Int64(data.count) < object.size {
            let count = min(object.size - Int64(data.count), 1 << 20)
            let part = try await client.readRange(object.readPath, offset: Int64(data.count), count: count, contentID: object.contentID)
            guard !part.isEmpty else { throw HouseholdError(L("The node could not read this file range.")) }
            data.append(part)
        }
        return data
    }

    static func summaries(from data: Data, archive: ChatArchive) throws -> [ChatSummary] {
        let index = try JSONDecoder().decode(IndexFile.self, from: data)
        var budget = 8 * 1024 * 1024
        let avatars = (index.avatars ?? [:]).filter { _, data in
            guard data.count <= 131072, data.count <= budget else { return false }
            budget -= data.count
            return true
        }
        return index.conversations.map {
            ChatSummary(id: $0.id, name: $0.name, isRoom: $0.is_room ?? false, lastTime: date($0.last_time),
                        lastPreview: $0.last_preview ?? "", messageCount: $0.messages ?? 0,
                        months: ($0.months ?? []).sorted(by: >), archive: archive,
                        avatar: $0.avatar.flatMap { $0.count <= 131072 ? $0 : nil },
                        ownerAvatar: index.owner_id.flatMap { avatars[$0] }, senderAvatars: avatars)
        }
    }

    /// The month file's path relative to its archive, which is also its
    /// associated data.
    static func monthName(_ chat: ChatSummary, month: String) -> String {
        "chats/" + chat.id + "/" + month + ".json"
    }

    static func messages(from data: Data, startingAt base: Int) throws -> [ChatMessage] {
        try JSONDecoder().decode(MonthFile.self, from: data).messages.enumerated().map { offset, row in
            ChatMessage(id: base + offset, time: date(row.time), fromMe: row.from_me ?? false, sender: row.sender ?? "",
                        type: row.type ?? 1, subType: row.sub_type ?? 0, text: row.text ?? "", senderID: row.sender_id ?? "")
        }
    }

    /// Go writes RFC 3339 with or without fractional seconds.
    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private struct IndexFile: Decodable {
        let conversations: [Conversation]
        let owner_id: String?
        let avatars: [String: Data]?
        struct Conversation: Decodable {
            let id: String
            let name: String
            let is_room: Bool?
            let last_time: String?
            let last_preview: String?
            let messages: Int?
            let months: [String]?
            let avatar: Data?
        }
    }

    private struct MonthFile: Decodable {
        let messages: [Row]
        struct Row: Decodable {
            let time: String?
            let from_me: Bool?
            let sender: String?
            let sender_id: String?
            let type: Int?
            let sub_type: Int?
            let text: String?
        }
    }
}

/// Chat archives are encrypted on the computer with a key derived from the
/// chat-backup password (§8a). The node only ever holds ciphertext.
enum ChatCrypto {
    private static let magic = Data("LPC1".utf8)
    private static let checkText = Data("lepan chat archive".utf8)

    struct KeyFile: Decodable {
        let version: Int
        let kdf: String
        let iterations: Int
        let salt: String
        let check: String
    }

    static func keyFile(_ data: Data) throws -> KeyFile {
        let file = try JSONDecoder().decode(KeyFile.self, from: data)
        guard file.version == 1, file.kdf == "pbkdf2-sha256", file.iterations >= 100_000,
              let salt = Data(base64Encoded: file.salt), salt.count >= 16 else {
            throw HouseholdError(L("This chat backup uses a format this app does not support. Update LePan."))
        }
        return file
    }

    /// Derives and checks the key; nil means the password is wrong.
    static func key(password: String, for file: KeyFile) -> SymmetricKey? {
        guard let salt = Data(base64Encoded: file.salt), let check = Data(base64Encoded: file.check) else { return nil }
        var derived = Data(count: 32)
        let password = Data(password.utf8)
        let status = derived.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(file.iterations),
                                         out.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        let key = SymmetricKey(data: derived)
        guard (try? open(check, name: "key-check", key: key)) == checkText else { return nil }
        return key
    }

    /// `"LPC1" ‖ nonce ‖ ciphertext ‖ tag`, bound to the file's relative name.
    static func open(_ data: Data, name: String, key: SymmetricKey) throws -> Data {
        guard data.count > magic.count + 28, data.prefix(magic.count) == magic else {
            throw HouseholdError(L("This chat backup file is damaged."))
        }
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(magic.count))
        do { return try AES.GCM.open(box, using: key, authenticating: Data(name.utf8)) }
        catch { throw HouseholdError(L("This chat backup file is damaged.")) }
    }
}

/// Derived chat keys, one per archive salt, kept only on this device.
enum ChatKeyStore {
    private static let service = "uk.inoku.lifedrive.chat-keys"

    static func load(salt: String) -> SymmetricKey? {
        var result: CFTypeRef?
        guard SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                   kSecAttrAccount: salt, kSecReturnData: true] as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    static func save(_ key: SymmetricKey, salt: String) {
        let data = key.withUnsafeBytes { Data($0) }
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: salt]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func forget() { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary) }
}
