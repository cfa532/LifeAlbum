import CryptoKit
import Darwin
import Foundation
import Security

struct PhotoBackupConfiguration: Codable, Equatable, Sendable {
    var scope: String
    var epoch: String
    var generation: UInt64
    var origin: String
    var wifiOnly: Bool
    // Optional for decoding the pre-release prototype; missing bindings force
    // fresh consent and discovery in the containing app.
    var nodeID: String? = nil
    var root: String? = nil
}

struct PhotoBackupReceipt: Codable, Sendable {
    var revision: String
    var path: String
}

struct PhotoBackupResource: Codable, Sendable {
    var key: String
    var revision: String
    var stem: String
    var fileExtension: String
    var month: String
    var id: String { photoBackupDigest(key + "\n" + revision) }
    var values: [String: String] {
        ["resource": id, "stem": stem, "extension": fileExtension, "month": month,
         "source_tag": String(photoBackupDigest(key).prefix(12))]
    }
}

struct PhotoBackupState: Codable {
    var scope: String?
    var generation: UInt64?
    var configuration: PhotoBackupConfiguration?
    var receipts: [String: PhotoBackupReceipt] = [:]
    // Written before a PhotoKit transaction. A process can die between either
    // write: jobs carry this resource ID so the next process can reconcile.
    var resources: [String: PhotoBackupResource] = [:]
    var lastCheck: Date?
    /// Identity of the most recently confirmed resource, in completion order.
    /// Capture dates and device deletions do not advance this marker.
    var lastSavedBackup: String?

    mutating func record(_ receipt: PhotoBackupReceipt, for key: String) {
        if let saved = receipts[key], (Double(saved.revision) ?? 0) > (Double(receipt.revision) ?? 0) { return }
        if let saved = receipts[key], saved.revision == receipt.revision && saved.path == receipt.path { return }
        receipts[key] = receipt
        lastSavedBackup = photoBackupDigest(key + "\n" + receipt.revision + "\n" + receipt.path)
    }
}

struct PhotoBackupAccess: Codable, Sendable {
    var nodeID: String
    var seed: Data
}

func photoBackupDigest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

enum PhotoBackupFailure: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self { case .unavailable(let message): return message }
    }
}

enum PhotoBackupStore {
    // A hint for an already-running foreground browser, never a background job.
    static let receiptChangedNotification = "uk.inoku.lifedrive.photo-receipt-changed"
    // Actual destinations come only from the paired node's authenticated RPC.
    // BackgroundUploadURLBase is a separate PhotoKit connectivity check.
    static func uploadOrigin(_ value: String) throws -> URL {
        guard let parts = URLComponents(string: value), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let url = parts.url else {
            throw PhotoBackupFailure.unavailable(L("The node needs a valid secure photo upload address."))
        }
        return url
    }
    private static let service = "uk.inoku.lifedrive.photos"

    private static func directory() throws -> URL {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.uk.inoku.lifedrive") else {
            throw PhotoBackupFailure.unavailable(L("Photo backup shared storage is unavailable."))
        }
        let directory = group.appendingPathComponent("PhotoBackup", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var excluded = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        return directory
    }

    // Separate processes must not replace one another's receipts or consent.
    // Never hold this lock during network access or PhotoKit change blocks.
    static func update<T>(persist: Bool = true, notifyReceiptChanges: Bool = false, _ change: (inout PhotoBackupState) throws -> T) throws -> T {
        let directory = try directory()
        let descriptor = open(directory.appendingPathComponent("state.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw PhotoBackupFailure.unavailable(L("Cannot open photo backup state.")) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw PhotoBackupFailure.unavailable(L("Cannot lock photo backup state.")) }
        defer { flock(descriptor, LOCK_UN) }
        let url = directory.appendingPathComponent("state.json")
        var state: PhotoBackupState
        if FileManager.default.fileExists(atPath: url.path) {
            state = try JSONDecoder().decode(PhotoBackupState.self, from: Data(contentsOf: url))
        } else { state = PhotoBackupState() }
        let previousBackup = state.lastSavedBackup
        let result = try change(&state)
        if persist {
            try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if notifyReceiptChanges && state.lastSavedBackup != previousBackup {
                CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                    CFNotificationName(rawValue: receiptChangedNotification as CFString), nil, nil, true)
            }
        }
        return result
    }

    static func read() throws -> PhotoBackupState { try update(persist: false) { $0 } }

    static func require(_ configuration: PhotoBackupConfiguration) throws {
        try Task.checkCancellation()
        guard try read().configuration == configuration else { throw CancellationError() }
    }

    private static func query() throws -> [CFString: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "LifeDrivePhotosKeychainGroup") as? String,
              !group.contains("$(") else { throw PhotoBackupFailure.unavailable(L("Photo backup keychain is unavailable.")) }
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                kSecAttrAccount: "active", kSecAttrAccessGroup: group]
    }

    static func saveAccess(_ access: PhotoBackupAccess) throws {
        let query = try query()
        let attributes: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(access),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PhotoBackupFailure.unavailable(L("Cannot save photo backup access ({0}).", status)) }
    }

    static func access() throws -> PhotoBackupAccess {
        var query = try query(); query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let bytes = result as? Data else {
            throw PhotoBackupFailure.unavailable(L("Unlock the phone and open LePan to restore photo backup access."))
        }
        return try JSONDecoder().decode(PhotoBackupAccess.self, from: bytes)
    }

    static func clearAccess() { if let query = try? query() { SecItemDelete(query as CFDictionary) } }
}
