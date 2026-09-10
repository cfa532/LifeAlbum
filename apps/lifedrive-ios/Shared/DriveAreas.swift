import Foundation

/// Navigation inside two separate private storage containers.
enum DriveArea: Equatable {
    case files
    case backup(String)

    var isFiles: Bool { self == .files }

    func contains(_ path: String) -> Bool {
        switch self {
        case .files: return true
        case .backup(let root): return root == "/" || path == root || path.hasPrefix(root + "/")
        }
    }
}
