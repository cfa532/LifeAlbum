import CryptoKit
import Foundation

/// The phone's half of signing a browser in.
///
/// The browser drew a code holding an ephemeral X25519 public key. This seals a
/// freshly minted passport to that key and hands the result to the node, which
/// holds it until the browser claims it. Nobody else can open it: the record is
/// readable without a session, deliberately, and this is why that costs nothing.
///
/// The envelope must match `apps/inoku-web-demo/src/qrLogin.ts` byte for byte.
/// Both sides are written out in full rather than sharing a library, so keep
/// them in step: sender public key, nonce, ciphertext; HKDF-SHA256 over the
/// X25519 secret salted with both public keys; the request token as the AEAD's
/// associated data, which stops a sealed envelope being replayed under a
/// different token.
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
            case .notALifeDriveCode: return "That code is not a LifeDrive sign-in."
            case .wrongHousehold: return "That code is for a different LifeDrive."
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
