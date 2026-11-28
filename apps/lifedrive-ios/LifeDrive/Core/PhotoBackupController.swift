import Foundation
import Photos

/// Main-app consent bridge. PhotoKit launches the separate extension afterward;
/// this object does not need to remain alive for registered uploads to run.
@MainActor
final class PhotoBackupController {
    // Per-node readiness and full Photos consent still gate registration.
    static let isAvailable = true
    private struct Plan: Equatable {
        var scope: String
        var credential: HouseholdCredential
        var generation: UInt64
        var root: String
        var wifiOnly: Bool
    }
    private var desired: Plan?
    private var work: Task<Void, Never>?
    private var revision = UUID()
    private var lastAttempt = Date.distantPast
    private var ready = false
    /// The node answered that it cannot take photo uploads (it has no direct
    /// HTTPS endpoint). That answer is as settled as a success, so it is asked
    /// again hourly, not every minute: each attempt is three node calls, and on
    /// a slow node two phones retrying every minute kept it busy most of the time.
    private var refusedByNode = false
    private var initialized = false
    private var lastCredential: HouseholdCredential?
    var statusChanged: ((String) -> Void)?
    var initialReceipts: (() -> [String: PhotoBackupReceipt])?

    func configure(scope: String?, credential: HouseholdCredential?, generation: UInt64,
                   root: String, enabled: Bool, wifiOnly: Bool) {
        guard Self.isAvailable else { return }
        let plan: Plan?
        if #available(iOS 26.5, *), enabled, let scope, let credential,
           PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized {
            plan = Plan(scope: scope, credential: credential, generation: generation, root: root, wifiOnly: wifiOnly)
        } else { plan = nil }
        if initialized && plan == desired && credential == lastCredential &&
            (work != nil || Date().timeIntervalSince(lastAttempt) < (ready || refusedByNode ? 3600 : 60)) { return }
        refusedByNode = false
        let old = desired
        let existing = try? PhotoBackupStore.read().configuration
        let reusable = plan.map { existing?.scope == $0.scope && existing?.generation == $0.generation && existing?.wifiOnly == $0.wifiOnly && existing?.nodeID == $0.credential.nodeID && existing?.root == $0.root } ?? false
        let revokeCredential = old?.credential ?? credential
        initialized = true
        lastCredential = credential
        desired = plan; ready = false
        revision = UUID()
        let run = revision
        let previous = work
        // Remove local authority before awaiting an offline node. A late RPC
        // response cannot re-enable it because every continuation checks run.
        if !reusable {
            try? PhotoBackupStore.update { $0.configuration = nil }
            PhotoBackupStore.clearAccess()
            if #available(iOS 26.5, *) { try? PHPhotoLibrary.shared().setUploadJobExtensionEnabled(false) }
        }
        lastAttempt = Date()
        if plan == nil {
            if enabled {
                statusChanged?(L("Photo-change backup needs iOS 26.5 or later and Full Access to Photos."))
            } else { statusChanged?(L("Photo-change backup is off.")) }
        } else { statusChanged?(L("Connecting photo-change backup to your node…")) }
        work = Task {
            await previous?.value
            // Revoke the previous epoch before accepting the next configuration.
            // Keep this operation even if a quick toggle superseded this task.
            var revoked = true
            if !reusable, let revokeCredential {
                do { _ = try await HouseholdClient(revokeCredential).call("photos.configure", ["enabled": "0"]) }
                catch { revoked = false }
            }
            guard revision == run else { return }
            guard let plan else { ready = revoked; work = nil; return }
            do {
                let broker = HouseholdClient(plan.credential)
                _ = try await broker.call("devices.set_sync_root", ["path": plan.root])
                try Task.checkCancellation()
                guard revision == run else { return }
                let epoch = reusable ? existing!.epoch : photoBackupDigest(UUID().uuidString)
                let reply = try await broker.call("photos.configure", ["enabled": "1", "epoch": epoch])
                try Task.checkCancellation()
                guard revision == run else { return }
                let origin = try PhotoBackupStore.uploadOrigin(reply["upload_origin"]?.stringValue ?? "")
                let config = PhotoBackupConfiguration(scope: plan.scope, epoch: epoch, generation: plan.generation,
                                                       origin: origin.absoluteString, wifiOnly: plan.wifiOnly,
                                                       nodeID: plan.credential.nodeID, root: plan.root)
                try PhotoBackupStore.saveAccess(PhotoBackupAccess(nodeID: plan.credential.nodeID, seed: plan.credential.seed))
                let savedReceipts = initialReceipts?() ?? [:]
                try PhotoBackupStore.update { state in
                    if state.scope != plan.scope || state.generation != plan.generation {
                        state = PhotoBackupState()
                    }
                    state.scope = plan.scope; state.generation = plan.generation
                    state.configuration = config
                    for (key, receipt) in savedReceipts { state.record(receipt, for: key) }
                }
                let api = PhotoBackupAPI(configuration: config, access: PhotoBackupAccess(nodeID: plan.credential.nodeID, seed: plan.credential.seed))
                defer { api.close() }
                let status = try await api.call("photos.status", values: [:])
                guard status["enabled"] as? Bool == true else {
                    throw PhotoBackupFailure.unavailable(L("Photo backup is not enabled on this node."))
                }
                guard revision == run else { return }
                if #available(iOS 27, *) {
                    let options = PHAssetResourceUploadJobOptions()
                    options.preventsExpensiveNetworkAccess = plan.wifiOnly
                    try PHPhotoLibrary.shared().enableUploadJobExtension(with: options)
                } else if #available(iOS 26.5, *) {
                    try PHPhotoLibrary.shared().setUploadJobExtensionEnabled(true)
                }
                ready = true
                statusChanged?(L("Photo-change backup is enabled. iOS can upload new photos while LePan is closed; timing is controlled by iOS."))
            } catch {
                guard revision == run else { return }
                // An offline recheck must not discard working jobs or their
                // credentials. Changed destinations/plans must pass readiness.
                if !reusable || (try? PhotoBackupStore.read().configuration) != existing {
                    try? PhotoBackupStore.update { $0.configuration = nil }
                    PhotoBackupStore.clearAccess()
                    if #available(iOS 26.5, *) { try? PHPhotoLibrary.shared().setUploadJobExtensionEnabled(false) }
                }
                if (error as? HouseholdError)?.message == "photo uploads need a direct HTTPS endpoint on this node" {
                    refusedByNode = true
                    statusChanged?(L("Your node needs a secure photo upload address. Regular backup is still available."))
                } else {
                    statusChanged?(L("Photo-change backup could not connect. Check the node’s HTTPS setup and open LePan again."))
                }
            }
            if revision == run { work = nil }
        }
    }

    /// Local-only comparison for the browser. An unreadable store is unknown,
    /// not evidence that the remote listing changed.
    func lastSavedBackup(scope: String?, generation: UInt64) -> String? {
        guard let scope else { return nil }
        guard let state = try? PhotoBackupStore.read() else { return nil }
        guard state.scope == scope, state.generation == generation else { return "" }
        // Older receipts predate the marker. Reconcile their listing once;
        // acknowledging those same receipts must not continually invalidate it.
        return state.lastSavedBackup ?? (state.receipts.isEmpty ? "" : "legacy-receipts")
    }

    func receipts(scope: String?, generation: UInt64) -> [String: PhotoBackupReceipt] {
        guard Self.isAvailable else { return [:] }
        guard let scope, let state = try? PhotoBackupStore.read(),
              state.scope == scope, state.generation == generation else { return [:] }
        return state.receipts
    }

    func record(key: String, receipt: PhotoBackupReceipt, scope: String?, generation: UInt64) {
        guard Self.isAvailable else { return }
        guard let scope else { return }
        try? PhotoBackupStore.update { state in
            guard state.scope == scope, state.generation == generation else { return }
            state.record(receipt, for: key)
        }
    }
}
