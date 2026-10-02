import Foundation

/// The last listing a node gave, kept so a relaunch has something to show.
///
/// Opening the drive is six round trips before the first row -- sign in, the
/// access check, drive_open, then the listing itself -- and on a household
/// connection that is seconds of spinner in front of a drive whose contents
/// almost never changed since the app was last open. The listing is written
/// after every successful refresh and read before the first call, so the phone
/// shows what it knows and corrects it when the node answers.
///
/// In the caches directory on purpose: losing it costs one listing, and the
/// drive itself is on the node.
enum DriveListingCache {
    private static let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("lifedrive-files-listings-v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()

    private static func file(_ nodeID: String) -> URL {
        root.appendingPathComponent("\(nodeID).json")
    }

    struct Snapshot: Codable {
        let generation: UInt64
        let objects: [DriveObject]
        var lastSavedPhotoBackup: String?
        var isComplete: Bool?
    }
    private static var generation: UInt64 { HouseholdStore.load().map(ContentReset.generation) ?? 0 }

    static func load(nodeID: String) -> [DriveObject] {
        loadSnapshot(nodeID: nodeID) ?? []
    }

    /// An empty successful listing is still a cache hit.
    static func loadSnapshot(nodeID: String) -> [DriveObject]? {
        readSnapshot(nodeID: nodeID)?.objects
    }

    static func readSnapshot(nodeID: String) -> Snapshot? {
        guard let data = try? Data(contentsOf: file(nodeID)) else { return nil }
        if let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            guard snapshot.generation == generation else { return nil }
            return Snapshot(generation: snapshot.generation, objects: DriveObject.uniqueListing(snapshot.objects),
                            lastSavedPhotoBackup: snapshot.lastSavedPhotoBackup, isComplete: snapshot.isComplete)
        }
        guard generation == 0,
              let objects = try? JSONDecoder().decode([DriveObject].self, from: data) else { return nil }
        return Snapshot(generation: 0, objects: DriveObject.uniqueListing(objects))
    }

    static func save(_ objects: [DriveObject], nodeID: String, lastSavedPhotoBackup: String? = nil, isComplete: Bool? = nil) {
        guard let data = try? JSONEncoder().encode(Snapshot(generation: generation, objects: DriveObject.uniqueListing(objects),
                                                          lastSavedPhotoBackup: lastSavedPhotoBackup, isComplete: isComplete)) else { return }
        try? data.write(to: file(nodeID), options: .atomic)
    }

    static func forget(nodeID: String) {
        try? FileManager.default.removeItem(at: file(nodeID))
    }
}
