import CryptoKit
import Foundation

/// The phone's half of signing a browser in.
///
/// The browser drew a code holding an ephemeral X25519 public key; this seals a
/// freshly minted passport to it and leaves the result on the node. The
/// hand-off record is world-readable by design, which costs nothing because
/// only that browser can open the envelope.
///
/// Layout, which must match `apps/inoku-web-demo/src/qrLogin.ts` exactly:
/// sender public key, nonce, ciphertext; HKDF-SHA256 over the X25519 secret
/// salted with both public keys; the token as AEAD associated data, so an
/// envelope cannot be replayed under a different one.
enum QRLoginEnvelope {
    static let scheme = "lifedrive://qr-login/v1"
    private static let kdfInfo = "lifedrive.qr-login/v1"

    /// What the camera read.
    struct Request: Equatable {
        let token: String
        let browserPublicKey: Data
        /// Empty when the browser was served by a node directly and had no
        /// household to name. The phone then trusts its own identity's node.
        let nodeID: String
        /// The address the browser reached the node on. Recorded for display:
        /// the phone deposits through its own node connection, which it already
        /// has, rather than through an address a scanned code supplied.
        let endpoint: String
    }

    enum Failure: LocalizedError {
        case notALifeDriveCode
        case wrongHousehold

        var errorDescription: String? {
            switch self {
            case .notALifeDriveCode: return L("That code is not a LifeDrive sign-in.")
            case .wrongHousehold: return L("That code is for a different LifeDrive.")
            }
        }
    }

    static func parse(_ scanned: String) throws -> Request {
        guard scanned.hasPrefix(scheme), let components = URLComponents(string: scanned),
              let items = components.queryItems else { throw Failure.notALifeDriveCode }
        let field = { (name: String) in items.first { $0.name == name }?.value ?? "" }
        let token = field("t")
        guard token.count >= 22, token.count <= 64, isBase64URL(token, length: nil),
              let publicKey = decodeBase64URL(field("k")), publicKey.count == 32 else {
            throw Failure.notALifeDriveCode
        }
        return Request(token: token, browserPublicKey: publicKey, nodeID: field("n"), endpoint: field("e"))
    }

    /// Seals the passport, plus the identity it belongs to, for one request.
    ///
    /// The identity travels inside the envelope rather than beside it in the
    /// record: the hand-off is world-readable, so a uid or a household label
    /// stored in the clear would tell a passer-by who lives here.
    static func seal(passport: String, identity: DeviceIdentity, for request: Request) throws -> String {
        if !request.nodeID.isEmpty && request.nodeID != identity.nodeID { throw Failure.wrongHousehold }
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let senderPublicKey = sender.publicKey.rawRepresentation
        let browserPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: request.browserPublicKey)
        let shared = try sender.sharedSecretFromKeyAgreement(with: browserPublicKey)
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: request.browserPublicKey + senderPublicKey,
            sharedInfo: Data(kdfInfo.utf8),
            outputByteCount: 32)
        let plaintext = try JSONSerialization.data(withJSONObject: [
            "ppt": passport,
            "uid": identity.uid,
            "label": identity.label,
            "public_username": identity.publicUsername,
            "node_id": identity.nodeID,
        ])
        let nonce = ChaChaPoly.Nonce()
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce,
                                      authenticating: Data(request.token.utf8))
        // The browser reads 32 bytes of key, 12 of nonce, then the rest.
        return encodeBase64URL(senderPublicKey + Data(nonce) + box.ciphertext + box.tag)
    }
}
