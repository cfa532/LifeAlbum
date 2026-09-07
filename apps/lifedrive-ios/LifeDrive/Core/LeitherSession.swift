import Foundation

/// The Leither session every authenticated call runs on.
///
/// The phone holds the key, so unlike a browser signed in by QR it can always
/// mint a fresh passport. A session is therefore renewed rather than lost, and
/// nothing here has to survive a restart: signing in again costs one signature.
actor LeitherSession {
    private let endpoint: NodeEndpoint
    private let renewAfter: TimeInterval = 45 * 60

    private var sid = ""
    private var uid = ""
    private var openedAt = Date.distantPast
    private var inFlight: Task<String, Error>?

    init(endpoint: NodeEndpoint) {
        self.endpoint = endpoint
    }

    var userID: String { uid }
    var isOpen: Bool { !sid.isEmpty }

    func client() async throws -> HproseClient {
        guard let node = await endpoint.current() else { throw LifeDriveError.node("lifedrive.node.unresolved") }
        return HproseClient(endpoint: node)
    }

    /// Returns a usable session id, opening or renewing one if needed.
    /// Concurrent callers share one sign-in rather than racing several.
    func sessionID() async throws -> String {
        if !sid.isEmpty && Date().timeIntervalSince(openedAt) < renewAfter { return sid }
        if let inFlight { return try await inFlight.value }
        let task = Task { try await signIn() }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    /// Drops the local session after the node has refused it. The node is told
    /// as well when it can be, so a stolen session id does not stay live for its
    /// full term.
    func close() async {
        let previous = sid
        sid = ""; uid = ""; openedAt = .distantPast
        guard !previous.isEmpty, let client = try? await client() else { return }
        _ = try? await client.invoke("Logout", [.string(previous), .string("LifeDrive sign out")])
    }

    func invalidate() {
        sid = ""; uid = ""; openedAt = .distantPast
    }

    private func signIn() async throws -> String {
        let passport = try DeviceIdentityStore.passport(validFor: 15)
        let client = try await client()
        let reply = try await client.invoke("LoginWithPPT", [.string(passport)])
        let record = reply.mapValue ?? [:]
        let newSID = record["Sid"]?.stringValue ?? record["sid"]?.stringValue ?? ""
        let newUID = record["Uid"]?.stringValue ?? record["uid"]?.stringValue ?? ""
        guard !newSID.isEmpty, !newUID.isEmpty else { throw LifeDriveError.node("lifedrive.auth.invalid_login_reply") }
        guard newUID == DeviceIdentityStore.current()?.uid else {
            // The node signed somebody in, but not the identity this phone
            // holds. Nothing may run on that session.
            _ = try? await client.invoke("Logout", [.string(newSID), .string("LifeDrive rejected inconsistent key identity")])
            throw LifeDriveError.node("lifedrive.auth.identity_mismatch")
        }
        sid = newSID; uid = newUID; openedAt = Date()
        return newSID
    }
}
