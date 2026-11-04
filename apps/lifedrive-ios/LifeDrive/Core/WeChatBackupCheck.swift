#if DEBUG
import Foundation
import CryptoKit

/// Explicit, on-device integration check. Reports counts only, never chat text or credentials.
enum WeChatBackupCheck {
    static func run(identity: DeviceIdentity, mode: String) async {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let report = documents.appendingPathComponent("wechat-backup-check-\(mode).json")
        let passwordFile = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wechat-backup-check-password")
        var result: [String: Any] = ["mode": mode, "status": "running"]
        func save() {
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: report, options: [.atomic])
            }
        }
        save()
        let client = DriveClient(identity: identity, backups: true)
        do {
            if mode == "off" || mode == "on" {
                let enabled = mode == "on"
                try await client.setChatBackup(enabled, app: "WeChat")
                var confirmed = false
                for _ in 0..<30 {
                    if let data = try await client.chatBackupJSON(app: "WeChat", name: "control"),
                       let control = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       control["version"] as? Int == 1, control["backup"] as? Bool == enabled {
                        confirmed = true
                        break
                    }
                    try await Task.sleep(for: .seconds(2))
                }
                guard confirmed else { throw HouseholdError("Control readback did not confirm the requested switch state.") }
                result["backup"] = enabled
            } else if mode == "verify" {
                defer { try? fm.removeItem(at: passwordFile) }
                let password = try String(contentsOf: passwordFile, encoding: .utf8)
                    .components(separatedBy: "\n")[0].trimmingCharacters(in: .newlines)
                let objects = try await client.list(requireComplete: true)
                let archives = ChatArchives.archives(for: .wechat, in: objects)
                guard !archives.isEmpty else { throw HouseholdError("No WeChat archive was listed.") }
                var conversations = 0, indexedMessages = 0, readMessages = 0, monthsRead = 0
                var rejectedWrongPassword = true, rejectedWrongPath = true, rejectedTampering = true
                for archive in archives {
                    let file = try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile, with: client))
                    guard let key = ChatCrypto.key(password: password, for: file) else {
                        throw HouseholdError("The configured archive password did not unlock the backup.")
                    }
                    rejectedWrongPassword = rejectedWrongPassword && ChatCrypto.key(password: password + UUID().uuidString, for: file) == nil
                    let sealed = try await ChatArchives.read(archive.index, with: client)
                    rejectedWrongPath = rejectedWrongPath && (try? ChatCrypto.open(sealed, name: "wrong-index.json", key: key)) == nil
                    var tampered = sealed
                    if !tampered.isEmpty { tampered[tampered.count - 1] ^= 1 }
                    rejectedTampering = rejectedTampering && (try? ChatCrypto.open(tampered, name: "index.json", key: key)) == nil
                    let index = try ChatCrypto.open(sealed, name: "index.json", key: key)
                    let chats = try ChatArchives.summaries(from: index, archive: archive)
                    conversations += chats.count
                    indexedMessages += chats.reduce(0) { $0 + $1.messageCount }
                    // Exercise newest and earlier-month reads using the reader's own parsing and crypto.
                    let samples = chats.sorted { $0.months.count > $1.months.count }.prefix(3)
                    for chat in samples {
                        for month in chat.months.prefix(2) {
                            let name = ChatArchives.monthName(chat, month: month)
                            guard let object = objects.first(where: { $0.path == archive.path + "/" + name + ".enc" }) else {
                                throw HouseholdError("A listed conversation month is missing from the backup.")
                            }
                            let plain = try ChatCrypto.open(try await ChatArchives.read(object, with: client), name: name, key: key)
                            readMessages += try ChatArchives.messages(from: plain, startingAt: 0).count
                            monthsRead += 1
                        }
                    }
                    ChatKeyStore.save(key, salt: file.salt)
                    guard ChatKeyStore.load(salt: file.salt) != nil else { throw HouseholdError("Archive key was not retained in Keychain.") }
                }
                guard let statusData = try await client.chatBackupJSON(app: "WeChat", name: "status"),
                      let status = try JSONSerialization.jsonObject(with: statusData) as? [String: Any],
                      status["version"] as? Int == 1, status["last_backup"] as? String != nil,
                      conversations > 0, readMessages > 0, monthsRead > 1,
                      rejectedWrongPassword, rejectedWrongPath, rejectedTampering else {
                    throw HouseholdError("Archive content, status, or encryption checks did not pass.")
                }
                result["archives"] = archives.count
                result["conversations"] = conversations
                result["indexed_messages"] = indexedMessages
                result["sample_messages_read"] = readMessages
                result["months_read"] = monthsRead
                result["wrong_password_rejected"] = rejectedWrongPassword
                result["wrong_path_rejected"] = rejectedWrongPath
                result["tampering_rejected"] = rejectedTampering
                result["keychain_retained"] = true
                result["last_backup"] = status["last_backup"]
                result["status_conversations"] = status["conversations"]
                result["status_messages"] = status["messages"]
                result["computer_present"] = !(status["computer"] as? String ?? "").isEmpty
            } else { throw HouseholdError("Unknown WeChat check mode.") }
            result["status"] = "passed"
        } catch {
            result["status"] = "failed"
            result["error"] = error.localizedDescription
        }
        result["finished_at"] = ISO8601DateFormatter().string(from: Date())
        save()
    }
}
#endif
