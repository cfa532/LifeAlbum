import Foundation

/// Only implemented integrations belong here. Identity and receipt namespaces
/// stay stable even if a source's display name changes.
enum SyncSource: String, CaseIterable, Identifiable, Sendable {
    case photos
    case files

    var id: String { rawValue }

    var name: String {
        switch self {
        case .photos: return L("Photos")
        case .files: return L("iOS Files")
        }
    }

    // Archive names are persistent storage identifiers, not localized labels.
    var directoryName: String {
        switch self {
        case .photos: return "Photos"
        case .files: return "Files"
        }
    }

    var receiptPrefix: String {
        switch self {
        case .photos: return "photo:"
        case .files: return "file:"
        }
    }

    func destination(in deviceRoot: String) -> String {
        deviceRoot + "/" + directoryName
    }
}

struct SyncSourceState {
    var message = L("Sync is off.")
    var isRunning = false
    var failure: String?
    var lastCompleted: Date?
    /// Persisted successful-copy receipts, retained across interrupted scans.
    var savedCopies = 0
    /// Source date of the newest item confirmed, retained across interruptions.
    var latestBackedUpDate: Date?
}
