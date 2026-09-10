import Foundation

/// Only implemented integrations belong here. Identity and receipt namespaces
/// stay stable even if a source's display name changes.
enum SyncSource: String, CaseIterable, Identifiable {
    case photos
    case files
    case wechat

    var id: String { rawValue }

    var name: String {
        switch self {
        case .photos: return "Photos"
        case .files: return "Files"
        case .wechat: return "WeChat"
        }
    }

    // Archive names are persistent storage identifiers, not localized labels.
    var directoryName: String {
        switch self {
        case .photos: return "Photos"
        case .files: return "Files"
        case .wechat: return "WeChat"
        }
    }

    var receiptPrefix: String {
        switch self {
        case .photos: return "photo:"
        case .files: return "file:"
        case .wechat: return "wechat:"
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
}
