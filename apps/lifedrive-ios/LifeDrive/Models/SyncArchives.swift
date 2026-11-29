import Foundation

/// Browsing reads the node's source folders, independently of whether this
/// phone has enabled a source. No local receipt is required to open a backup.
struct SyncAppArchive: Identifiable {
    let path: String
    let deviceRoot: String
    let isLegacy: Bool
    var id: String { path }
}

struct SyncAppEntry: Identifiable {
    /// The persisted directory name, never a localized display label.
    let directory: String
    let archives: [SyncAppArchive]
    var id: String { directory }

    var source: SyncSource? {
        SyncSource.allCases.first { $0.directoryName == directory }
    }

    var name: String { source?.name ?? directory }

    var systemImage: String {
        switch source {
        case .photos: return "photo.on.rectangle"
        case .files: return "folder"
        case nil: return "square.stack.3d.up"
        }
    }
}

enum SyncArchives {
    static func apps(in objects: [DriveObject], currentDeviceRoot: String) -> [SyncAppEntry] {
        let folders = objects.filter(\.isFolder)
        // Older enrollments have no shared device-to-folder registry. Discover
        // their documented top-level namespace; preserve this phone's opaque
        // saved destination even when it differs from that convention.
        var deviceRoots = Set(folders.filter { $0.parentPath == "/" }.map(\.path))
        if currentDeviceRoot.hasPrefix("/"), currentDeviceRoot != "/" { deviceRoots.insert(currentDeviceRoot) }
        let builtInDirectories = SyncSource.allCases.map(\.directoryName)
        var grouped = Dictionary(uniqueKeysWithValues: builtInDirectories.map { ($0, [SyncAppArchive]()) })
        for folder in folders {
            let directory = (folder.path as NSString).lastPathComponent
            // Chat app folders appear through Settings → Chat apps instead.
            // "LINE Media" is the retired Tier-1 media bucket; LINE now lives in
            // the chat-apps section, so it is not listed as a sync source.
            if deviceRoots.contains(folder.parentPath), directory != "iOS", directory != "LINE Media", ChatApp(rawValue: directory) == nil {
                grouped[directory, default: []].append(SyncAppArchive(
                    path: folder.path, deviceRoot: folder.parentPath, isLegacy: false))
            } else if builtInDirectories.contains(directory),
                      (folder.parentPath as NSString).lastPathComponent == "iOS" {
                let deviceRoot = (folder.parentPath as NSString).deletingLastPathComponent
                if deviceRoots.contains(deviceRoot) {
                    grouped[directory, default: []].append(SyncAppArchive(
                        path: folder.path, deviceRoot: deviceRoot, isLegacy: true))
                }
            }
        }
        return grouped.map { directory, archives in
            SyncAppEntry(directory: directory, archives: archives.sorted {
                let leftIsCurrent = $0.deviceRoot == currentDeviceRoot
                let rightIsCurrent = $1.deviceRoot == currentDeviceRoot
                if leftIsCurrent != rightIsCurrent { return leftIsCurrent }
                if $0.deviceRoot == $1.deviceRoot && $0.isLegacy != $1.isLegacy { return !$0.isLegacy }
                return $0.path.localizedStandardCompare($1.path) == .orderedAscending
            })
        }.sorted {
            let leftRank = builtInDirectories.firstIndex(of: $0.directory) ?? builtInDirectories.count
            let rightRank = builtInDirectories.firstIndex(of: $1.directory) ?? builtInDirectories.count
            if leftRank != rightRank { return leftRank < rightRank }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
