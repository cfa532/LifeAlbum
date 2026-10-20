import CryptoKit
import Foundation

/// Display metadata only. Credentials and pending approval codes are never cached here.
struct NodeInfoSnapshot: Codable {
    var storage: StorageSettings?
    var profile: OwnerProfile?
    var version = ""
    var nodeName = ""
    var devices: [[String: String]] = []
    var members: [[String: String]] = []

    static func displayRows(_ rows: [[String: HproseValue]]) -> [[String: String]] {
        // Backup folders use stable identifiers rather than device labels.
        // Keep their association so cached listings can still show the name.
        let fields: Set<String> = ["id", "label", "platform", "state", "added_at", "last_seen",
                                   "manage_devices", "display_name", "sync_root"]
        return rows.map { row in
            row.filter { fields.contains($0.key) }.compactMapValues(\.stringValue)
        }
    }
}

enum NodeInfoCache {
    private static func file(for identity: DeviceIdentity) -> URL {
        let scope = [identity.cacheIdentity, identity.uid, identity.household?.deviceID ?? "local"]
        let data = (try? JSONEncoder().encode(scope)) ?? Data()
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lifedrive-node-info-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent(name + ".json")
    }

    static func load(for identity: DeviceIdentity) -> NodeInfoSnapshot {
        guard let data = try? Data(contentsOf: file(for: identity)),
              let snapshot = try? JSONDecoder().decode(NodeInfoSnapshot.self, from: data) else {
            return NodeInfoSnapshot()
        }
        return snapshot
    }

    static func save(_ snapshot: NodeInfoSnapshot, for identity: DeviceIdentity) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: file(for: identity), options: [.atomic, .completeFileProtection])
    }

    static func forget(_ identity: DeviceIdentity) {
        try? FileManager.default.removeItem(at: file(for: identity))
    }
}
