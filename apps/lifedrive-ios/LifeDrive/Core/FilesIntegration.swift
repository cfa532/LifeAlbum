import FileProvider
import Foundation

/// Serialize domain changes even if Settings is dismissed during registration.
actor FilesIntegration {
    static let shared = FilesIntegration()
    private var pending: Task<Void, Error>?

    /// FileProvider resolves only this app's domains. Other providers and local
    /// folders return no identifier and remain valid auto-sync sources.
    static func owns(_ url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            NSFileProviderManager.getIdentifierForUserVisibleFile(at: url) { _, domain, _ in
                continuation.resume(returning: domain != nil)
            }
        }
    }

    func enabled(for credential: HouseholdCredential) async -> Bool {
        _ = try? await pending?.value
        let id = FilesAccess.domainID(for: credential)
        guard (try? FilesAccess.load(id)) != nil,
              let domains = try? await NSFileProviderManager.domains() else { return false }
        return domains.contains { $0.identifier == id }
    }

    func setEnabled(_ enabled: Bool, credential: HouseholdCredential) async throws {
        let previous = pending
        let task = Task {
            _ = try? await previous?.value
            let id = FilesAccess.domainID(for: credential)
            if enabled {
                guard let active = HouseholdStore.load(), FilesAccess.domainID(for: active) == id else {
                    throw DeviceIdentityError.notPaired
                }
                let health = try await DriveClient(identity: active.identity).householdCall("health")
                guard health["file_provider_writes"]?.intValue == 1 else {
                    throw HouseholdError(L("Update your LifeDrive node before enabling Files integration."))
                }
                try FilesAccess.save(active)
                do {
                    let domains = try await NSFileProviderManager.domains()
                    if !domains.contains(where: { $0.identifier == id }) {
                        try await NSFileProviderManager.add(NSFileProviderDomain(identifier: id, displayName: L("LifeDrive")))
                    }
                } catch {
                    try? FilesAccess.revoke(id)
                    throw error
                }
            } else {
                // Remove authorization first; a lingering domain cannot read the
                // replacement identity even when system removal fails.
                try FilesAccess.revoke(id)
                for domain in try await NSFileProviderManager.domains() where domain.identifier == id {
                    try await NSFileProviderManager.remove(domain)
                }
                if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FilesAccess.appGroup) {
                    let metadata = group.appendingPathComponent("FilesMetadata/" + id.rawValue, isDirectory: true)
                    if FileManager.default.fileExists(atPath: metadata.path) {
                        try FileManager.default.removeItem(at: metadata)
                    }
                }
            }
        }
        pending = task
        try await task.value
    }

    func signalChanges(for credential: HouseholdCredential) async {
        let domain = NSFileProviderDomain(identifier: FilesAccess.domainID(for: credential), displayName: L("LifeDrive"))
        guard (try? FilesAccess.load(domain.identifier)) != nil,
              let manager = NSFileProviderManager(for: domain) else { return }
        try? FilesAccess.invalidateCatalog(domain.identifier)
        try? await manager.signalEnumerator(for: .workingSet)
    }
}
