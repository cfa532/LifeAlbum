import Foundation

/// Main-app background requests use this policy. Backup writes and network
/// downloads have separate sessions; File Provider keeps its existing transport.
struct BackupTransferPolicy: Sendable {
    let scope: String
    let source: String
    let wifiOnly: Bool
}

enum BackupTransferContext {
    @TaskLocal static var policy: BackupTransferPolicy?
}

/// Sends already-encrypted Leither requests from durable files. The
/// system owns a submitted transfer even after our worker or process stops.
/// Replies lost with the process are recovered through upload_status and the
/// existing node receipts, never by blindly replaying a signed request.
@MainActor
final class BackupUploadTransport: NSObject, URLSessionDataDelegate {
    static let shared = BackupUploadTransport()
    static let identifier = "uk.inoku.lifedrive.backup-transfers"
    static let networkIdentifier = "uk.inoku.lifedrive.network-downloads"
    static let networkDownloads = BackupUploadTransport(identifier: networkIdentifier)
    private let sessionIdentifier: String

    override convenience init() { self.init(identifier: Self.identifier) }
    private init(identifier: String) {
        sessionIdentifier = identifier
        super.init()
    }
    private struct Submission: Codable {
        let id: UUID
        let scope: String
        let source: String
    }
    private var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
    private var responses: [UUID: Data] = [:]
    private var eventCompletion: (() -> Void)?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15 * 60
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()
    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(sessionIdentifier == Self.identifier ? "BackupRequests" : "NetworkDownloadRequests", isDirectory: true)
    }

    func reconnect(completion: (() -> Void)? = nil) {
        if let completion { eventCompletion = completion }
        _ = session
    }

    func upload(_ original: URLRequest, policy: BackupTransferPolicy) async throws -> Data {
        try Task.checkCancellation()
        let submission = Submission(id: UUID(), scope: policy.scope, source: policy.source)
        let description = String(decoding: try JSONEncoder().encode(submission), as: UTF8.self)
        let bodyURL = directory.appendingPathComponent(submission.id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var requestDirectory = directory
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try requestDirectory.setResourceValues(attributes)
        guard let body = original.httpBody else { throw URLError(.badURL) }
        try body.write(to: bodyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var request = original
        request.httpBody = nil
        request.allowsCellularAccess = !policy.wifiOnly
        request.allowsExpensiveNetworkAccess = !policy.wifiOnly
        request.allowsConstrainedNetworkAccess = !policy.wifiOnly
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: bodyURL)
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let task = session.uploadTask(with: request, fromFile: bodyURL)
                task.taskDescription = description
                waiters[submission.id] = continuation
                task.resume()
            }
        } onCancel: {
            // Suspension/expiration relinquishes the waiter, not the transfer.
            // Explicit consent changes call cancel(scope:source:) separately.
            Task { @MainActor in
                self.waiters.removeValue(forKey: submission.id)?.resume(throwing: CancellationError())
                self.responses.removeValue(forKey: submission.id)
            }
        }
    }

    /// Reconcile only after in-flight writes settle. Otherwise a reopened app
    /// could send an old offset while the system is still uploading that chunk.
    func drain(scope: String) async throws {
        while true {
            try Task.checkCancellation()
            let tasks = await session.allTasks
            if !tasks.contains(where: { Self.submission($0)?.scope == scope }) { return }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    func cancel(scope: String, source: String? = nil) async {
        for task in await session.allTasks {
            guard let submission = Self.submission(task), submission.scope == scope,
                  source == nil || submission.source == source else { continue }
            task.cancel()
        }
    }

    func reconcile(activeScope: String?, enabledSources: Set<String>) async {
        let tasks = await session.allTasks
        for task in tasks {
            guard let submission = Self.submission(task) else { task.cancel(); continue }
            if submission.scope != activeScope || !enabledSources.contains(submission.source) { task.cancel() }
        }
        // Files can survive a force-quit after iOS has cancelled its transfers.
        let retained = Set(tasks.compactMap { Self.submission($0)?.id.uuidString })
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            if !retained.contains(url.lastPathComponent), UUID(uuidString: url.lastPathComponent) != nil {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    nonisolated private static func submission(_ task: URLSessionTask) -> Submission? {
        task.taskDescription.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Submission.self, from: $0) }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            guard let submission = Self.submission(dataTask), waiters[submission.id] != nil else { return }
            // Bound reply buffering: upload metadata or a network-read chunk.
            // Network downloads request at most 1 MiB of original bytes.
            guard (responses[submission.id]?.count ?? 0) + data.count <= 8 * 1024 * 1024 else {
                dataTask.cancel(); return
            }
            responses[submission.id, default: Data()].append(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard let submission = Self.submission(task) else { return }
            let response = responses.removeValue(forKey: submission.id) ?? Data()
            let waiter = waiters.removeValue(forKey: submission.id)
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(submission.id.uuidString))
            if let error { waiter?.resume(throwing: error) }
            else if let http = task.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                waiter?.resume(returning: response)
            } else { waiter?.resume(throwing: URLError(.badServerResponse)) }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let completion = eventCompletion
            eventCompletion = nil
            completion?()
        }
    }
}
