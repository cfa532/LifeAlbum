import Foundation

/// Only implemented integrations belong here. Identity and receipt namespaces
/// stay stable even if a source's display name changes.
enum SyncSource: String, CaseIterable, Identifiable {
    case photos
    case files

    var id: String { rawValue }

    var name: String {
        switch self {
        case .photos: return "Photos"
        case .files: return "iOS Files"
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
    var message = "Sync is off."
    var isRunning = false
    var failure: String?
    var lastCompleted: Date?
    /// Source date of the newest item confirmed during the current/latest scan.
    var latestBackedUpDate: Date?
}
