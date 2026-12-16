import Foundation
import os
import Combine

/// Leither admits one invocation per application. Queue our own calls rather
/// than letting foreground reads and background uploads reject one another.
private actor MAppCalls {
    static let shared = MAppCalls()
    private struct Waiting {
        let id: UUID
        let priority: Int
        let continuation: CheckedContinuation<Void, Error>
    }
    private var active = Set<String>()
    private var waiting: [String:[Waiting]] = [:]
    func acquire(_ key:String, priority: Int) async throws {
        try Task.checkCancellation()
        if active.insert(key).inserted {return}
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting[key,default:[]].append(Waiting(id: id, priority: priority, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(key, id: id) }
        }
    }
    private func cancel(_ key: String, id: UUID) {
        guard var queue = waiting[key], let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let cancelled = queue.remove(at: index)
        waiting[key] = queue.isEmpty ? nil : queue
        cancelled.continuation.resume(throwing: CancellationError())
    }
    func release(_ key:String) {
        if var queue=waiting[key], !queue.isEmpty {
            // Stable within a priority; foreground reads pass queued covers and backups.
            let priority = queue.map(\.priority).max()!
            let next=queue.remove(at: queue.firstIndex(where: { $0.priority == priority })!)
            waiting[key]=queue.isEmpty ? nil : queue
            next.continuation.resume()
        } else {active.remove(key)}
    }
}

/// A warm-ahead cover request (`warm=1`) waits behind the screen's own cover
/// requests: it only prepares covers nobody is looking at yet.
func coverPriority(_ operation: String, _ values: [String: String]) -> Int {
    values["warm"] == "1" ? -2 : mediaRequestPriority(operation)
}

func mediaRequestPriority(_ operation: String) -> Int {
    if ["network.read", "file_read", "file.ticket", "file_ticket", "drive_download", "read", "download", "stat"].contains(operation) { return 1 }
    if ["network.preview", "network.previews", "video_poster", "thumbnails", "preview", "previews"].contains(operation) { return -1 }
    return 0
}

/// One HTTP transport for everything the app asks a node.
///
/// The web client needs two: a WebSocket for `LoginWithPPT` and HTTP for
/// `RunMApp`. That split is a browser artefact. Measured against a live node,
/// `/webapi/` answers `LoginWithPPT`, `GetVar` and `Logout` as readily as it
/// answers `RunMApp`, so the phone speaks one protocol to one endpoint.
struct HproseClient: Sendable {
    let endpoint: URL
    var timeout: TimeInterval = 45
    var reachabilityNodeID: String?
    var backupTransfer: BackupTransferPolicy?

    init(endpoint: URL, timeout: TimeInterval = 45, reachabilityNodeID: String? = nil,
         backupTransfer: BackupTransferPolicy? = nil) {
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
        self.reachabilityNodeID = reachabilityNodeID
        self.backupTransfer = backupTransfer
    }

    /// One session for every foreground call. Its resource interval bounds the
    /// whole exchange: the per-request timeout only measures idle time, so a
    /// reply that trickles bytes never trips it, and one slow exchange would
    /// hold the app's single per-app call slot -- and every spinner behind it --
    /// for as long as the shared session's default allows, which is days.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration)
    }()

    /// Gives up on an address that never accepted the connection. URLSession has
    /// no connection timeout, only the 60 s one for a slow reply, so a dead address
    /// held a call, and every call queued behind it, for that long. Until the node
    /// accepts, none of the request body can be sent. Same limit as Android.
    private final class ConnectLimit: NSObject, URLSessionTaskDelegate, Sendable {
        private let expired = OSAllocatedUnfairLock(initialState: false)
        var gaveUp: Bool { expired.withLock { $0 } }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak task, expired] in
                guard let task, task.state == .running, task.countOfBytesSent == 0 else { return }
                expired.withLock { $0 = true }
                task.cancel()
            }
        }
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
        let connecting = ConnectLimit()
        do {
            if let backupTransfer {
                let transport: BackupUploadTransport
                if backupTransfer.source == "network-download" {
                    transport = await BackupUploadTransport.networkDownloads
                } else {
                    transport = await BackupUploadTransport.shared
                }
                data = try await transport.upload(request, policy: backupTransfer)
            } else {
                (data, _) = try await Self.session.data(for: request, delegate: connecting)
            }
        } catch let error as URLError where error.code == .cancelled && connecting.gaveUp {
            throw HproseError.transport(URLError(.timedOut).localizedDescription)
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
        if let reachabilityNodeID { await NodeConnection.shared.responded(reachabilityNodeID) }
        return try HproseReader.result(from: data)
    }

    /// Whether the phone itself has no way to send anything. A connection that
    /// dropped mid-call is deliberately not here: that one may well be the node,
    /// and it is the case a second try fixes.
    private static func meansOffline(_ code: URLError.Code) -> Bool {
        [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(code)
    }

    /// The name Leither gives the node it runs on. Public, like `hostid`, so no
    /// session is opened.
    func nodeName() async throws -> String {
        let info = try await invoke("GetVar", [.string(""), .string("nodeinfo")])
        guard case .map(let fields) = info, let name = fields["nodeName"]?.stringValue else {
            throw HproseError.malformedResponse
        }
        return name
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
                 appID: String = LifeDrive.appID, priority: Int? = nil) async throws -> [String: HproseValue] {
        try await runMApp(entry, arguments: arguments, appID: appID,
                          priority: priority ?? mediaRequestPriority(values["op"] ?? entry)) { values }
    }

    /// `prepare` builds the request only once this call holds the application's
    /// turn. A household request carries the time it was signed and the node
    /// refuses it 90 s later; signed before queueing behind this phone's other
    /// calls, it could reach a busy node already expired.
    func runMApp(_ entry: String, arguments: [HproseValue] = [], appID: String = LifeDrive.appID, priority: Int,
                 prepare: () async throws -> [String: String]) async throws -> [String: HproseValue] {
        let gate=endpoint.absoluteString+"|"+appID
        try await MAppCalls.shared.acquire(gate, priority: priority)
        do {
            try Task.checkCancellation()
            let result=try await runMAppOnce(entry,request:try await prepare(),arguments:arguments,appID:appID)
            await MAppCalls.shared.release(gate)
            return result
        } catch {await MAppCalls.shared.release(gate);throw error}
    }

    private func runMAppOnce(_ entry:String,request values:[String:String],arguments:[HproseValue],appID:String) async throws -> [String:HproseValue] {
        var payload: [String: HproseValue] = [
            "aid": .string(appID),
            "ver": .string(LifeDrive.appVersion),
            "api_version": .string(LifeDrive.apiVersion),
            "request_id": .string("ios_\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(8))"),
        ]
        for (key, value) in values { payload[key] = .string(value) }
        var reply:HproseValue = .null
        for attempt in 0..<4 {
            do { reply=try await invoke("RunMApp", [.string(entry), .map(payload), .list(arguments)]);break }
            catch HproseError.remote(let message) where message.hasPrefix("app busy: another request is still running for this app") && attempt<3 {
                // This explicit engine rejection happens before the entry runs.
                try await Task.sleep(for:.milliseconds(250*(attempt+1)))
            }
        }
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
    static let webClient = "http://drive.lepan.org"

    static func webClientURL(forNode nodeID: String) -> URL? {
        URL(string: nodeID.isEmpty ? webClient : "\(webClient)/?n=\(nodeID)")
    }

    /// The same client, served by the node itself.
    ///
    /// Worth offering because it is not a smaller version of the public route
    /// but a different one: measured on one household's own Mac, the node's LAN
    /// address served a file at 11 MB/s while its public address managed 32 KB/s
    /// -- the same machine, the same file, the difference being a router sending
    /// traffic out to the internet and back to reach a machine beside it.
    ///
    /// A browser cannot make that choice for itself. A page served from a public
    /// name may not open a connection into a private address at all unless it is
    /// a secure context, so it is stuck on the slow route no matter what it
    /// knows. A page served *by* the node has a private origin already, and the
    /// question never arises.
    ///
    /// The page is addressed as the published object `/mm/<app>:last/`, not as
    /// `/entry?aid=`. Leither serves `/mm/` directly, while `/entry` runs the
    /// MApp to return the same `index.html` and so waits behind every call
    /// already queued for LifeDrive's interpreter -- measured at 24 s for a
    /// pairing link that `/mm/` served in about a millisecond.
    static func nodeClientURL(at node: URL) -> URL? {
        URL(string: "\(node.absoluteString)/mm/\(appID):\(appVersion)/")
    }

    /// Whether an address is on the household's own network rather than out on
    /// the internet.
    static func isHouseholdAddress(_ node: URL) -> Bool {
        guard let host = node.host else { return false }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        if octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) { return true }
        return octets[0] == 172 && (16...31).contains(octets[1])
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

private enum AttemptOutcome<T: Sendable>: Sendable {
    case answered(T)
    case cutOff
}

/// Node reachability is independent of authentication and file availability.
/// Shared with the file provider so every client uses the same request policy.
@MainActor
final class NodeConnection: ObservableObject {
    static let shared = NodeConnection()
    @Published private(set) var offline = false
    private var nodeID = ""
    private var generation = 0
    private var replies = 0
    private var nextCheck = Date.distantPast
    private var failedChecks = 0
    private var probe: (@Sendable () async throws -> Void)?
    private var pending: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    /// Whether the app is in front, and how many times it has left: together they
    /// tell a read whether the app went away while it was running.
    @Published private(set) var active = false
    private var departures = 0
    var recovered: (() -> Void)?

    func configure(nodeID: String, checkImmediately: Bool = true, probe: @escaping @Sendable () async throws -> Void) {
        if self.nodeID == nodeID { self.probe = probe; return }
        reset()
        self.nodeID = nodeID; self.probe = probe
        if checkImmediately { Task { await check() } }
    }
    func reset() {
        generation += 1; pending?.cancel(); pending = nil; timer?.cancel()
        nodeID = ""; probe = nil; offline = false; nextCheck = .distantPast; failedChecks = 0
    }
    /// Returning to the front verifies the connection at once, whether or not it
    /// was Offline: a suspended app's sockets may be gone, and the screens that
    /// reload on return should find either a connection the check just re-made
    /// (a failed probe retires the address, so the second attempt rediscovers the
    /// node) or the Offline row -- never an error about a connection lost while
    /// the app was away.
    func setActive(_ value: Bool) {
        if active && !value { departures += 1 }
        active = value
        timer?.cancel()
        guard value else { return }
        nextCheck = .distantPast; failedChecks = 0
        Task { await check() }
    }
    /// A lost connection, already retried where that is safe, with a node that
    /// then failed its check too. The Offline row says so and clears itself on
    /// recovery, so a screen shows no error of its own for it.
    func explains(_ error: Error) -> Bool { Self.connectionFailure(error) && offline }
    func responded(_ node: String) {
        guard !nodeID.isEmpty, node == nodeID else { return }
        replies += 1
        let wasOffline = offline
        offline = false; timer?.cancel()
        nextCheck = .distantPast; failedChecks = 0
        if wasOffline { recovered?() }
    }
    private func schedule() {
        timer?.cancel()
        guard active, offline, !nodeID.isEmpty else { return }
        let delay = max(0, nextCheck.timeIntervalSinceNow)
        timer = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await check()
        }
    }
    func check(attempts: Int = 2) async {
        if let pending { await pending.value; return }
        guard let probe, !nodeID.isEmpty else { return }
        let run = generation, before = replies, node = nodeID
        let task = Task {
            var reached = false
            for attempt in 0..<attempts {
                do {
                    if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
                    try Task.checkCancellation()
                    try await probe()
                    reached = true; break
                } catch is CancellationError { return }
                catch { }
            }
            guard !Task.isCancelled, run == generation else { return }
            if reached { responded(node) }
            else if before == replies {
                offline = true
                // 15 s, doubling to 5 min. Only a check that was due counts, so a burst
                // of failing requests cannot push the next one out.
                if Date() >= nextCheck {
                    failedChecks += 1
                    nextCheck = Date().addingTimeInterval(min(300, 15 * pow(2, Double(min(failedChecks - 1, 5)))))
                }
            }
            pending = nil; schedule()
        }
        pending = task
        await task.value
    }
    /// Every read of the node goes through here, so this is where a read survives
    /// the app leaving the screen. iOS suspends the app soon after it leaves: a read
    /// begun in front then either fails or hangs on a socket that is gone until its
    /// timeout. Neither is the node's doing, so neither reaches the person: a read
    /// the app left during is sent again as soon as the app is back -- at once if
    /// it already failed, and by cutting it off if it is still waiting. A screen
    /// awaiting it simply gets its answer later. Writes keep their own rules, and so
    /// do background transfers and work begun in the background, which iOS lets run
    /// and whose failures are real.
    func request<T: Sendable>(node: String, replayable: Bool,
                              action: @escaping @Sendable () async throws -> T) async throws -> T {
        guard replayable, active, BackupTransferContext.policy == nil else {
            return try await send(node: node, replayable: replayable, action: action)
        }
        return try await resumingAcrossBackground { try await self.send(node: node, replayable: true, action: action) }
    }

    /// The same rule for reads that do not go to the paired node (a share link's
    /// sender), whose reachability is not tracked here.
    func resumingAcrossBackground<T: Sendable>(_ attempt: @escaping @Sendable () async throws -> T) async throws -> T {
        guard active, BackupTransferContext.policy == nil else { return try await attempt() }
        while true {
            let departed = departures
            do {
                let outcome = try await withThrowingTaskGroup(of: AttemptOutcome<T>.self) { group in
                    group.addTask { .answered(try await attempt()) }
                    group.addTask { await self.returned(since: departed); return .cutOff }
                    defer { group.cancelAll() }
                    return try await group.next()!
                }
                if case .answered(let value) = outcome { return value }
            } catch {
                guard departures != departed, !Task.isCancelled else { throw error }
                await returned(since: departed)
            }
            try Task.checkCancellation()
        }
    }

    /// Returns once the app is in front again after leaving since `departed`.
    private func returned(since departed: Int) async {
        for await now in $active.values where now && departures != departed { return }
    }

    private func send<T: Sendable>(node: String, replayable: Bool,
                                   action: @Sendable () async throws -> T) async throws -> T {
        let run = generation, before = replies
        do {
            let result = try await action()
            if run == generation { responded(node) }
            return result
        } catch {
            guard Self.connectionFailure(error), run == generation else { throw error }
            if replayable {
                try await Task.sleep(for: .seconds(2))
                guard run == generation else { throw CancellationError() }
                do {
                    let result = try await action()
                    if run == generation { responded(node) }
                    return result
                } catch {
                    guard Self.connectionFailure(error) else { throw error }
                }
            }
            try Task.checkCancellation()
            if run == generation, node == nodeID, before == replies { await check(attempts: 1) }
            throw error
        }
    }
    nonisolated static func connectionFailure(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let error = error as? URLError {
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                    .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
        }
        if let error = error as? HouseholdError { return error.isConnectionFailure }
        if let error = error as? LifeDriveError {
            return ["lifedrive.device.offline", "lifedrive.node.unresolved", "lifedrive.node.unreachable"].contains(error.code)
        }
        if let error = error as? HproseError {
            switch error { case .offline, .transport: return true; default: return false }
        }
        return false
    }
    /// May this household request go again after a lost connection? A read always
    /// may. A catalog change may when it names its operation: the node keeps a receipt
    /// per `operation_id` and answers a repeat with the first result, even when the
    /// first attempt did land and only its reply was lost. Without an ID the node
    /// would use each attempt's nonce, and the change would simply run twice. A
    /// network folder import and a video conversion are the same: the node hands a
    /// repeat the job its operation_id already started.
    nonisolated static func replayable(_ op: String, _ values: [String: String]) -> Bool {
        readOnly(op) || (["folder_create", "object_move", "object_copy", "backup_copy_to_files", "object_trash", "trash_restore", "object_purge",
                          "network.import_folder", "video.convert"].contains(op)
                         && values["operation_id"] != nil)
    }
    nonisolated static func readOnly(_ op: String) -> Bool {
        ["identity.get", "content.state", "drive_list", "trash_list", "drive_search", "health", "profile_get",
         "storage_get", "devices.list", "household.members", "share_list", "pending_list", "file_read", "file_get_info", "file.ticket", "access_check", "upload_status",
         "video_poster", "network.list", "network.browse", "network.read", "network.preview", "network.previews", "network.discover", "network.shares", "thumbnails",
         "video.convert_failures", "chat.deletions"].contains(op)
    }
}
