import Foundation
import Photos

/// Main-app consent bridge. PhotoKit launches the separate extension afterward;
/// this object does not need to remain alive for registered uploads to run.
@MainActor
final class PhotoBackupController {
    // Deferred until Apple approval and per-owner node wiring is validated.
    // The Photos target is also excluded from the containing app's build.
    // See docs/LIFEDRIVE_PHOTO_UPLOAD_FOLLOWUP.md before changing either gate.
    static let isAvailable = false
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
            (ready || work != nil || Date().timeIntervalSince(lastAttempt) < 60) { return }
        let old = desired
        let existing = try? PhotoBackupStore.read().configuration
        let reusable = plan.map { existing?.scope == $0.scope && existing?.generation == $0.generation && existing?.wifiOnly == $0.wifiOnly && existing?.origin == PhotoBackupStore.origin } ?? false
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
        if #available(iOS 26.5, *), reusable, previous == nil,
           PHPhotoLibrary.shared().uploadJobExtensionEnabled,
           let savedAccess = try? PhotoBackupStore.access(), savedAccess.nodeID == credential?.nodeID,
           savedAccess.seed == credential?.seed {
            ready = true
            statusChanged?(L("Photo-change backup is enabled. iOS can upload new photos while LePan is closed; timing is controlled by iOS."))
            return
        }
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
                guard reply["upload_origin"]?.stringValue == PhotoBackupStore.origin else {
                    _ = try? await broker.call("photos.configure", ["enabled": "0"])
                    throw PhotoBackupFailure.unavailable(L("Your node needs the secure photo upload address at lepan.org."))
                }
                let config = PhotoBackupConfiguration(scope: plan.scope, epoch: epoch, generation: plan.generation,
                                                       origin: PhotoBackupStore.origin, wifiOnly: plan.wifiOnly)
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
                _ = try await api.call("photos.status", values: [:])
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
                try? PhotoBackupStore.update { $0.configuration = nil }
                PhotoBackupStore.clearAccess()
                statusChanged?(L("Photo-change backup could not connect. Check the node’s HTTPS setup and open LePan again."))
            }
            if revision == run { work = nil }
        }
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
