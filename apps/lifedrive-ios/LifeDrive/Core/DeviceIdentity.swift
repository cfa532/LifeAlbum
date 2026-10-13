import CryptoKit
import Foundation
import Security

/// The identity the phone holds, and the passports it signs with it.
///
/// This is the piece the whole QR-login design exists to move. In the browser
/// the same key lives in IndexedDB as a non-extractable WebCrypto handle, which
/// is the best a page can do and still forces the page onto HTTPS. On a phone
/// the key belongs in the Keychain, which is where a private key belongs, and
/// nothing about holding it constrains how the app reaches the node.
struct DeviceIdentity: Sendable, Equatable {
    let appID: String
    let uid: String
    let label: String
    let publicUsername: String
    /// The node this household's drive lives on, written into the file by
    /// `lifeDrive-owner.sh`, which runs on that node. Identities issued before
    /// node-id routing do not carry it and cannot be used, because nothing on
    /// the phone can supply one.
    let nodeID: String
    var household: HouseholdCredential? = nil
    var cacheIdentity: String { household.map { "\(nodeID).\($0.userID).\($0.driveMID)" } ?? nodeID }

    func named(_ name: String) -> DeviceIdentity {
        var credential = household
        credential?.label = name
        return DeviceIdentity(appID: appID, uid: uid, label: name,
                              publicUsername: publicUsername, nodeID: nodeID, household: credential)
    }
}

enum DeviceIdentityError: LocalizedError {
    case invalidFile
    case wrongApplication
    case missingNode
    case notPaired
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidFile: return L("That is not a valid LifeDrive device identity.")
        case .wrongApplication: return L("That identity belongs to a different LifeDrive.")
        case .missingNode: return L("That identity was issued before LifeDrive addressed nodes by id. Create a new one on your node.")
        case .notPaired: return L("This phone is not holding a LifeDrive identity.")
        case .keychain(let status): return L("The Keychain refused the device key ({0}).", status)
        }
    }
}

enum DeviceIdentityStore {
    private static let service = "uk.inoku.lifedrive.device-identity"
    private static let metadataKey = "lifedrive.device-identity.metadata"

    /// Imports the JSON bundle the node's setup script prints or writes.
    ///
    /// The 32-byte seed goes straight into the Keychain and the parsed copy is
    /// wiped: everything after this point signs through `Keychain`, so the
    /// secret exists in memory only for the length of this function.
    static func install(bundle data: Data, expecting appID: String) throws -> DeviceIdentity {
        guard data.count <= 64 * 1024,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DeviceIdentityError.invalidFile
        }
        guard raw["type"] as? String == "lifedrive-device-identity",
              raw["version"] as? Int == 1,
              raw["key_type"] as? String == "sodiumv2",
              let bundleAppID = raw["app_id"] as? String, isBase64URL(bundleAppID, length: nil), bundleAppID.count >= 8,
              let uid = raw["uid"] as? String, isBase64URL(uid, length: 27),
              let label = (raw["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty, label.count <= 80,
              let publicUsername = raw["public_username"] as? String,
              let encodedPublic = raw["public_key"] as? String, isBase64URL(encodedPublic, length: 43),
              let encodedPrivate = raw["private_key"] as? String,
              raw["signer_info"] is String else {
            throw DeviceIdentityError.invalidFile
        }
        guard bundleAppID == appID else { throw DeviceIdentityError.wrongApplication }
        guard let nodeID = raw["node_id"] as? String, isBase64URL(nodeID, length: 27) else {
            throw DeviceIdentityError.missingNode
        }
        guard var secret = decodeBase64URL(encodedPrivate), secret.count == 32 || secret.count == 64,
              let publicKey = decodeBase64URL(encodedPublic), publicKey.count == 32 else {
            throw DeviceIdentityError.invalidFile
        }
        defer { secret.resetBytes(in: 0..<secret.count) }
        // sodium stores the seed followed by the public key. CryptoKit wants the
        // seed alone.
        var seed = secret.prefix(32)
        defer { seed.resetBytes(in: 0..<seed.count) }
        guard let signingKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed),
              signingKey.publicKey.rawRepresentation == publicKey else {
            // A file whose halves do not agree is a corrupted or hand-edited
            // bundle, and signing with it would produce passports the node
            // rejects with no explanation.
            throw DeviceIdentityError.invalidFile
        }
        try storeSeed(Data(seed))
        let identity = DeviceIdentity(appID: bundleAppID, uid: uid, label: label,
                                      publicUsername: publicUsername, nodeID: nodeID)
        let metadata: [String: String] = [
            "app_id": identity.appID, "uid": identity.uid, "label": identity.label,
            "public_username": identity.publicUsername, "node_id": identity.nodeID,
            "signer_info": raw["signer_info"] as? String ?? "",
        ]
        UserDefaults.standard.set(metadata, forKey: metadataKey)
        return identity
    }

    static func current() -> DeviceIdentity? {
        if let credential = HouseholdStore.load() { return credential.identity }
        guard let metadata = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: String],
              let appID = metadata["app_id"], let uid = metadata["uid"], let label = metadata["label"],
              let nodeID = metadata["node_id"], loadSeed() != nil else { return nil }
        return DeviceIdentity(appID: appID, uid: uid, label: label,
                              publicUsername: metadata["public_username"] ?? "", nodeID: nodeID)
    }

    /// Change metadata only, preserving the active key and every binding field.
    /// Refuse a late response from an identity that has since been replaced.
    static func updateLabel(_ name: String, matching expected: DeviceIdentity) throws -> DeviceIdentity {
        guard let active = current(), active.appID == expected.appID, active.uid == expected.uid,
              active.cacheIdentity == expected.cacheIdentity,
              active.household?.deviceID == expected.household?.deviceID else {
            throw DeviceIdentityError.notPaired
        }
        let updated = active.named(name)
        if let credential = updated.household {
            try HouseholdStore.save(credential)
        } else {
            guard var metadata = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: String] else {
                throw DeviceIdentityError.notPaired
            }
            metadata["label"] = name
            UserDefaults.standard.set(metadata, forKey: metadataKey)
        }
        return updated
    }

    static func forget() {
        HouseholdStore.forget()
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
        UserDefaults.standard.removeObject(forKey: metadataKey)
    }

    /// Mints the passport a Leither session is opened with.
    ///
    /// It is exactly the object the web client signs for itself --
    /// `CertFor=Self;EndTime=…;SignTime=…` over Ed25519, wrapped with the signer
    /// id and info -- so `LoginWithPPT` needs nothing new to accept it, and the
    /// same call serves both signing this phone in and signing a browser in by
    /// QR. Only the period differs: a hand-off pass is short because the browser
    /// cannot renew it.
    static func passport(validFor minutes: Int) throws -> String {
        guard let metadata = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: String],
              let uid = metadata["uid"], let seed = loadSeed() else { throw DeviceIdentityError.notPaired }
        let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        let signedAt = Date()
        let expiresAt = signedAt.addingTimeInterval(TimeInterval(minutes * 60))
        let payload = "CertFor=Self;EndTime=\(utcStamp(expiresAt));SignTime=\(utcStamp(signedAt));"
        let signature = try signingKey.signature(for: Data(payload.utf8))
        let passport: [String: Any] = [
            "Signature": signature.base64EncodedString(),
            "SignerID": uid,
            "SignerInfo": metadata["signer_info"] ?? "",
            "KeyType": "sodiumv2",
            "Version": 1,
            "Data": payload,
        ]
        let encoded = try JSONSerialization.data(withJSONObject: passport)
        return String(decoding: encoded, as: UTF8.self)
    }

    // MARK: - Keychain

    private static func storeSeed(_ seed: Data) throws {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
        let status = SecItemAdd([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecValueData: seed,
            // The key is needed whenever the app runs, including to sign a
            // browser in; it must not leave this device, because a second copy
            // of a device key is the hazard this whole design removes.
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ] as CFDictionary, nil)
        guard status == errSecSuccess else { throw DeviceIdentityError.keychain(status) }
    }

    private static func loadSeed() -> Data? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ] as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else { return nil }
        return data
    }
}

private func utcStamp(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let pad = { (value: Int) in String(format: "%02d", value) }
    return "\(parts.year ?? 0)\(pad(parts.month ?? 0))\(pad(parts.day ?? 0))\(pad(parts.hour ?? 0))\(pad(parts.minute ?? 0))\(pad(parts.second ?? 0))UTC"
}

func isBase64URL(_ value: String, length: Int?) -> Bool {
    if let length, value.count != length { return false }
    if value.isEmpty { return false }
    return value.allSatisfy { character in
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
    }
}

func decodeBase64URL(_ value: String) -> Data? {
    var normalized = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    normalized += String(repeating: "=", count: (4 - normalized.count % 4) % 4)
    return Data(base64Encoded: normalized)
}

func encodeBase64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// Expands the compact device QR (`"t":"ldq"`) into the full device identity that
/// `DeviceIdentityStore.install(bundle:)` already imports.
///
/// A full identity QR is 113x113 modules because `signer_info` is a ~770 character Go
/// certificate that repeats the device ID and public key around constant type metadata.
/// The compact QR carries only what is unique (seed, the certificate's signature and
/// name); this rebuilds the same certificate bytes. `signerInfo` must stay identical to
/// `buildSignerInfo` in the installer (apps/lifedrive-installer-public/bin/lifedrive.js)
/// and to CompactIdentity in the Android app.
enum CompactIdentity {
    private static func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    private static let certificatePrefix = bytes("307f030101085369676e496e666f01ff80000102010c426173655369676e496e666f01ff8200010444617461010c0000002eff810301010c426173655369676e496e666f01ff82000101010e426173655369676e496e666f563101ff8400000065ff830301010e426173655369676e496e666f563101ff8400010601095369676e6174757265010a0001085369676e65724944010c00010a5369676e6572496e666f010a0001074b657954797065010c00010756657273696f6e0106000102504b010a000000")
    private static let keyPrefix = bytes("0b0c0008736f6469756d76322f7f0301010f536f6469756d4b657950616972563201ff80000101010d536f6469756d4b65795061697201ff8200000029ff810301010d536f6469756d4b65795061697201ff820001020102536b010a000102506b010a00000027ff80010220")
    private static let bodyHead = bytes("ff8001010140")
    private static let afterID = bytes("0208") + Data("sodiumv2".utf8) + bytes("0101000001")

    /// Go gob unsigned integer: one byte below 128, else a byte-count marker and the big-endian value.
    private static func gobUint(_ value: Int) -> Data {
        if value < 128 { return Data([UInt8(value)]) }
        var digits: [UInt8] = []
        var rest = value
        while rest > 0 { digits.insert(UInt8(rest % 256), at: 0); rest /= 256 }
        return Data([UInt8(256 - digits.count)] + digits)
    }

    static func signerInfo(signature: Data, uid: String, publicKey: Data, name: String) -> String {
        let keyBlob = keyPrefix + publicKey + Data([0, 0])
        let certificate = Data("CertPK=\(encodeBase64URL(keyBlob))==;CertPKID=\(uid);name=\(name);".utf8)
        let body = bodyHead + signature + Data([1, 27]) + Data(uid.utf8) + afterID + gobUint(certificate.count) + certificate + Data([0])
        return (certificatePrefix + gobUint(body.count) + body).base64EncodedString()
    }

    /// Returns `data` unchanged unless it is a compact device QR.
    static func expanded(_ data: Data) throws -> Data {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], raw["t"] as? String == "ldq" else { return data }
        guard let appID = raw["a"] as? String, let nodeID = raw["n"] as? String, let uid = raw["u"] as? String,
              let label = raw["l"] as? String, let name = raw["c"] as? String,
              let encodedSeed = raw["s"] as? String, let seed = decodeBase64URL(encodedSeed), seed.count == 32,
              let encodedSignature = raw["g"] as? String, let signature = decodeBase64URL(encodedSignature), signature.count == 64,
              let signingKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
            throw DeviceIdentityError.invalidFile
        }
        let publicKey = signingKey.publicKey.rawRepresentation
        let bundle: [String: Any] = [
            "type": "lifedrive-device-identity", "version": 1, "key_type": "sodiumv2", "app_id": appID, "node_id": nodeID,
            "uid": uid, "label": label, "public_username": raw["o"] as? String ?? "",
            "public_key": encodeBase64URL(publicKey), "private_key": encodedSeed,
            "signer_info": signerInfo(signature: signature, uid: uid, publicKey: publicKey, name: name),
        ]
        return try JSONSerialization.data(withJSONObject: bundle)
    }
}
