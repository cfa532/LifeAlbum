import Foundation

/// One HTTP transport for everything the app asks a node.
///
/// The web client needs two: a WebSocket for `LoginWithPPT` and HTTP for
/// `RunMApp`. That split is a browser artefact. Measured against a live node,
/// `/webapi/` answers `LoginWithPPT`, `GetVar` and `Logout` as readily as it
/// answers `RunMApp`, so the phone speaks one protocol to one endpoint.
struct HproseClient: Sendable {
    let endpoint: URL
    var timeout: TimeInterval = 45

    init(endpoint: URL, timeout: TimeInterval = 45) {
        // Callers hold a node origin; the RPC lives under /webapi/.
        //
        // The trailing slash is not cosmetic. Leither answers /webapi with a 307
        // to /webapi/, and through the node-id gateway that Location is relative
        // to the node's own root -- so the /n/<id> prefix is lost and the
        // redirect lands on a 404. Built from the string rather than
        // appendingPathComponent, which is free to drop the slash; URL.path
        // drops it too, which is why the old idempotence check never matched.
        var origin = endpoint.absoluteString
        while origin.hasSuffix("/") { origin.removeLast() }
        if origin.hasSuffix("/webapi") { origin.removeLast("/webapi".count) }
        self.endpoint = URL(string: origin + "/webapi/") ?? endpoint
        self.timeout = timeout
    }

    func invoke(_ method: String, _ arguments: [HproseValue]) async throws -> HproseValue {
        var writer = HproseWriter()
        writer.writeCall(method, arguments: arguments)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/hprose", forHTTPHeaderField: "Content-Type")
        request.httpBody = writer.stream
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            // The caller went away -- SwiftUI cancels a screen's .task when the
            // screen does, so leaving a tab cancels whatever it was loading.
            // That is not the node failing, and must not be retried or reported
            // as one.
            throw CancellationError()
        } catch let error as URLError where Self.meansOffline(error.code) {
            // The request never left the phone. Saying the node stopped
            // answering would send someone to look at a node that is fine.
            throw HproseError.offline
        } catch {
            throw HproseError.transport(error.localizedDescription)
        }
        return try HproseReader.result(from: data)
    }

    /// Whether the phone itself has no way to send anything. A connection that
    /// dropped mid-call is deliberately not here: that one may well be the node,
    /// and it is the case a second try fixes.
    private static func meansOffline(_ code: URLError.Code) -> Bool {
        [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(code)
    }

    /// Unwraps the envelope every LifeDrive entry answers with, so a caller sees
    /// either the `data` map or the node's own error code. The code is carried
    /// through unchanged because the app decides what to say about it -- an
    /// expired share and a refused write are not the same message.
    /// `appID` is the published application to run the entry against. It is the
    /// compiled-in one everywhere except the bootstrap path -- a node found through
    /// an entry page is running the application that page names, and asking it
    /// under a constant baked into this build would be asking about a different
    /// application that node may not hold.
    func runMApp(_ entry: String, request values: [String: String], arguments: [HproseValue] = [],
                 appID: String = LifeDrive.appID) async throws -> [String: HproseValue] {
        var payload: [String: HproseValue] = [
            "aid": .string(appID),
            "ver": .string(LifeDrive.appVersion),
            "api_version": .string(LifeDrive.apiVersion),
            "request_id": .string("ios_\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(8))"),
        ]
        for (key, value) in values { payload[key] = .string(value) }
        let reply = try await invoke("RunMApp", [.string(entry), .map(payload), .list(arguments)])
        if reply["success"]?.boolValue == true, let data = reply["data"]?.mapValue {
            return data
        }
        let code = reply["error"]?["code"]?.stringValue ?? "lifedrive.remote.unavailable"
        throw LifeDriveError.node(code)
    }
}

/// The one published LifeDrive application, the same id the web client uses.
enum LifeDrive {
    static let appID = "FKI2uZtAp6ZjUeecxQ4PvBq4bvK"

    /// The published web client, and the household it should open.
    ///
    /// Plain HTTP on purpose. A browser refuses to load `http://host:port` from
    /// a secure page, and every address a node advertises is exactly that, so a
    /// client served over HTTPS can only reach a drive through something
    /// holding a certificate -- which means somebody else's machine in the
    /// middle of a household's files. The node id travels in the link because
    /// one shared client cannot know whose drive it is: the sign-in code names
    /// where the pass will be left, and the phone leaves it only at home.
    static let webClient = "http://drive.inoku.uk"

    static func webClientURL(forNode nodeID: String) -> URL? {
        URL(string: nodeID.isEmpty ? webClient : "\(webClient)/?n=\(nodeID)")
    }
    static let appVersion = "last"
    static let apiVersion = "v1"
}

/// A code the node returned. Kept as the code rather than a sentence so the
/// screens can phrase it, and so `isAuthenticationFailure` can spot the ones
/// that mean the session is gone.
struct LifeDriveError: LocalizedError {
    let code: String
    /// What actually went wrong underneath, when the code alone does not say.
    /// A dropped connection and a refused one are both "unreachable" to a
    /// person, and only this tells them apart afterwards.
    var detail: String?

    static func node(_ code: String) -> LifeDriveError { LifeDriveError(code: code) }

    var isAuthenticationFailure: Bool {
        ["auth", "login", "session", "permission_denied", "access_denied", "invalid_sid", "expired"]
            .contains { code.contains($0) }
    }

    var errorDescription: String? { code }
}
