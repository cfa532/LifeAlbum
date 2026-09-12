#if DEBUG
import FileProvider
import Foundation
import UIKit

/// Explicitly invoked device diagnostic; never runs during a normal launch.
/// Uses only synthetic files in a uniquely named folder and reports no keys.
enum FilesIntegrationCheck {
    /// Recoverable cleanup of old successful diagnostics, after matching every
    /// descendant and every byte. A same-named folder with user content stays.
    static func cleanupVerifiedFixtures(identity: DeviceIdentity) async {
        let drive = DriveClient(identity: identity)
        let report = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("files-check-cleanup.json")
        var removed: [String] = [], skipped: [String] = []
        try? Data("{\"status\":\"running\"}".utf8).write(to: report, options: .atomic)
        do {
            let objects = try await drive.list(requireComplete: true)
            let prefix = "LifeDrive Files check "
            let folders = objects.filter {
                let suffix = $0.displayName.dropFirst(prefix.count)
                return $0.isFolder && $0.parentPath == "/" && $0.displayName.hasPrefix(prefix) &&
                    suffix.count == 8 && suffix.allSatisfy { "0123456789ABCDEF".contains($0) }
            }
            let first = Data((0..<(256 * 1024)).map { UInt8($0 % 251) })
            let second = Data((0..<(512 * 1024)).map { UInt8(($0 + 17) % 253) })
            for folder in folders {
                let files = objects.filter { $0.path.hasPrefix(folder.path + "/") }
                var verified = files.count <= 2
                for file in files {
                    guard !file.isFolder, file.parentPath == folder.path,
                          ["transfer-check.bin", "node-readback.bin"].contains(file.displayName),
                          file.size == first.count || file.size == second.count else { verified = false; break }
                    let data = try await drive.readRange(file.path, offset: 0, count: file.size)
                    if file.displayName == "node-readback.bin" {
                        verified = verified && data == first
                    } else { verified = verified && (data == first || data == second) }
                }
                guard verified else { skipped.append(folder.displayName); continue }
                do { try await drive.trash(folder.path) }
                catch {
                    guard error.localizedDescription.contains("trash.already_contains_path") else { throw error }
                    // A prior failed diagnostic can exist both in Files and
                    // Trash. Preserve both recoverable copies with a new name.
                    let name = folder.displayName + " (cleanup " + String(UUID().uuidString.prefix(8)) + ")"
                    try await drive.move(folder.path, to: "/", named: name)
                    try await drive.trash("/" + name)
                }
                removed.append(folder.displayName)
            }
            let remaining = try await drive.list(requireComplete: true)
            let absent = removed.allSatisfy { name in !remaining.contains { $0.parentPath == "/" && $0.displayName == name } }
            let result: [String: Any] = ["movedToTrash": removed, "skipped": skipped, "verifiedAbsent": absent]
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            let result: [String: Any] = ["movedToTrash": removed, "skipped": skipped, "error": error.localizedDescription]
            try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }

    @MainActor static func run(identity: DeviceIdentity) async {
        let idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled }
        let report = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("files-integration-check.json")
        var steps: [String] = []
        func record(_ status: String, _ error: String? = nil) {
            var result: [String: Any] = ["status": status, "steps": steps, "node": identity.nodeID]
            result["updatedAt"] = ISO8601DateFormatter().string(from: Date())
            if let error { result["error"] = error }
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: report, options: .atomic)
            }
        }
        record("running")
        do {
            guard let credential = identity.household else { throw HouseholdError("This device needs a household identity.") }
            try await FilesIntegration.shared.setEnabled(true, credential: credential)
            steps.append("Files domain registered with shared Keychain access")
            record("running")
            let domain = NSFileProviderDomain(identifier: FilesAccess.domainID(for: credential), displayName: "LifeDrive")
            guard let manager = NSFileProviderManager(for: domain) else { throw HouseholdError("Files provider unavailable.") }
            let root = try await manager.getUserVisibleURL(for: .rootContainer)
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            let folderName = "LifeDrive Files check " + String(UUID().uuidString.prefix(8))
            let folder = root.appendingPathComponent(folderName, isDirectory: true)
            let file = folder.appendingPathComponent("transfer-check.bin")
            let nodePath = "/" + folderName + "/transfer-check.bin"
            let drive = DriveClient(identity: identity)
            let first = Data((0..<(256 * 1024)).map { UInt8($0 % 251) })
            let second = Data((0..<(512 * 1024)).map { UInt8(($0 + 17) % 253) })
            try await Task.detached {
                try coordinate(folder) { url in
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                }
                try coordinate(file) { try first.write(to: $0) }
            }.value
            steps.append("Created synthetic file through the system Files location: " + nodePath)
            record("running")
            try await confirm(drive, path: nodePath, data: first)
            steps.append("Initial upload verified byte-for-byte on the node")
            record("running")
            try await Task.detached {
                try coordinate(file, options: .forReplacing) { try second.write(to: $0, options: .atomic) }
            }.value
            steps.append("Local replacement coordinated; waiting for node confirmation")
            record("running")
            try await confirm(drive, path: nodePath, data: second)
            steps.append("Replacement upload verified byte-for-byte on the node")
            record("running")
            let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: local) }
            let source = local.appendingPathComponent("node-readback.bin")
            try first.write(to: source)
            _ = try await drive.upload(source, into: "/" + folderName, kind: "file") { _ in }
            try await manager.signalEnumerator(for: .workingSet)
            let folderID = NSFileProviderItemIdentifier("path:" + encodeBase64URL(Data(("/" + folderName).utf8)))
            try await manager.signalEnumerator(for: folderID)
            let providerURL = folder.appendingPathComponent("node-readback.bin")
            // Signaling schedules enumeration; it doesn't mean the new child
            // is already present in the system's local namespace.
            let received = try await readWhenEnumerated(providerURL)
            guard received == first else { throw HouseholdError("Download through Files did not match the original bytes.") }
            steps.append("Node-created file downloaded through Files and verified byte-for-byte")
            try await drive.trash("/" + folderName)
            try await manager.signalEnumerator(for: .rootContainer)
            steps.append("Moved this diagnostic's generated folder to recoverable Trash")
            record("passed")
        } catch { record("failed", error.localizedDescription) }
    }

    private static func readWhenEnumerated(_ url: URL) async throws -> Data {
        let deadline = Date().addingTimeInterval(90)
        while true {
            do {
                return try await Task.detached {
                    let coordinator = NSFileCoordinator()
                    var coordinationError: NSError?
                    var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
                    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
                        result = Result { try Data(contentsOf: target) }
                    }
                    if let coordinationError { throw coordinationError }
                    return try result.get()
                }.value
            } catch {
                let failure = error as NSError
                guard failure.domain == NSCocoaErrorDomain,
                      [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(failure.code),
                      Date() < deadline else { throw error }
                try await Task.sleep(for: .seconds(3))
            }
        }
    }

    private static func coordinate(_ url: URL, options: NSFileCoordinator.WritingOptions = [], write: (URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var writeError: Error?
        coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError) { target in
            do { try write(target) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError as NSError? { throw error }
    }

    private static func confirm(_ drive: DriveClient, path: String, data: Data) async throws {
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            if let list = try? await drive.list(requireComplete: true),
               let file = list.first(where: { $0.path == path }), file.size == data.count,
               let read = try? await drive.readRange(path, offset: 0, count: Int64(data.count)), read == data { return }
            try await Task.sleep(for: .seconds(3))
        }
        throw HouseholdError("The Files upload was not confirmed on the node within three minutes. Keep LifeDrive enabled in Files and inspect the pending transfer.")
    }
}
#endif
