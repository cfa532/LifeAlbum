import CryptoKit
import FileProvider
import Foundation
import Security

/// Only opted-in household credentials enter the shared Keychain group. The
/// existing app-only identity is neither moved nor made dependent on Files.
enum FilesAccess {
    static let appGroup = "group.uk.inoku.lifedrive"
    private static let service = "uk.inoku.lifedrive.files-access"

    static func domainID(for credential: HouseholdCredential) -> NSFileProviderDomainIdentifier {
        let scope = [LifeDrive.appID, credential.nodeID, credential.userID,
                     credential.driveMID, credential.deviceID].joined(separator: ":")
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return NSFileProviderDomainIdentifier(digest)
    }

    private static func query(_ identifier: NSFileProviderDomainIdentifier) throws -> [CFString: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "LifeDriveFilesKeychainGroup") as? String,
              !group.isEmpty, !group.contains("$(") else {
            throw HouseholdError(L("Files access is not configured in this build."))
        }
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                kSecAttrAccount: identifier.rawValue, kSecAttrAccessGroup: group]
    }

    static func load(_ identifier: NSFileProviderDomainIdentifier) throws -> HouseholdCredential {
        var lookup = try query(identifier)
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let bytes = result as? Data,
              let credential = try? JSONDecoder().decode(HouseholdCredential.self, from: bytes),
              domainID(for: credential) == identifier else {
            throw NSFileProviderError(.notAuthenticated)
        }
        return credential
    }

    static func save(_ credential: HouseholdCredential) throws {
        let id = domainID(for: credential)
        let changed = (try? load(id)) != credential
        let lookup = try query(id)
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(credential),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let added = SecItemAdd(lookup.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard added == errSecSuccess else { throw DeviceIdentityError.keychain(added) }
        } else if status != errSecSuccess { throw DeviceIdentityError.keychain(status) }
        if changed { try invalidateCatalog(id) }
    }

    static func metadataDirectory(_ identifier: NSFileProviderDomainIdentifier) throws -> URL {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
            throw NSFileProviderError(.notAuthenticated)
        }
        let directory = group.appendingPathComponent("FilesMetadata/" + identifier.rawValue, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func catalogRevision(_ identifier: NSFileProviderDomainIdentifier) throws -> Data {
        let url = try metadataDirectory(identifier).appendingPathComponent("catalog-revision")
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return Data() }
    }

    /// Shared by the app and extension so a known change bypasses the metadata
    /// cache, including when a catalog request was already in flight.
    static func invalidateCatalog(_ identifier: NSFileProviderDomainIdentifier) throws {
        let url = try metadataDirectory(identifier).appendingPathComponent("catalog-revision")
        try Data(UUID().uuidString.utf8).write(to: url,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func revoke(_ identifier: NSFileProviderDomainIdentifier) throws {
        let status = SecItemDelete(try query(identifier) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeviceIdentityError.keychain(status)
        }
    }

}
