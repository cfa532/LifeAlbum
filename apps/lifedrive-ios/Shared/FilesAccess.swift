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
        let lookup = try query(domainID(for: credential))
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(credential),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let added = SecItemAdd(lookup.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard added == errSecSuccess else { throw DeviceIdentityError.keychain(added) }
        } else if status != errSecSuccess { throw DeviceIdentityError.keychain(status) }
    }

    static func revoke(_ identifier: NSFileProviderDomainIdentifier) throws {
        let status = SecItemDelete(try query(identifier) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeviceIdentityError.keychain(status)
        }
    }

}
