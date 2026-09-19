import Foundation

/// The share extension's handoff to the app: what other apps shared waits here
/// until the app stages it into its upload queue.
///
/// The extension never talks to the node. iOS can stop it at any moment and its
/// memory budget is a fraction of the app's, so it only copies bytes into the
/// group container and records which app sent them. The app owns the resumable
/// upload. The two never run at once in practice -- a share sheet is in front
/// only while the app is backgrounded -- so the index needs no locking.
enum SharedInbox {
    private static let group = "group.uk.inoku.lifedrive"

    struct Record: Codable, Identifiable, Sendable {
        let id: UUID
        let folder: String
        let name: String
    }

    private static var root: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("SharedInbox", isDirectory: true)
    }

    static func fileURL(for record: Record) -> URL {
        (root ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(record.id.uuidString, isDirectory: true)
            .appendingPathComponent(record.name)
    }

    static func load() -> [Record] {
        guard let root, let data = try? Data(contentsOf: root.appendingPathComponent("inbox.json")) else { return [] }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }

    /// Copies a received file in and records the app it arrived from.
    static func receive(_ source: URL, folder: String, name: String? = nil) throws -> Record {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let record = Record(id: UUID(), folder: folder, name: name ?? source.lastPathComponent)
        let destination = fileURL(for: record)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // A provider behind the item may hand out a URL whose read needs scope.
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: source, to: destination)
        var records = load()
        records.append(record)
        try save(records, root: root)
        return record
    }

    static func remove(_ record: Record) {
        guard let root else { return }
        try? FileManager.default.removeItem(at: fileURL(for: record).deletingLastPathComponent())
        var records = load()
        records.removeAll { $0.id == record.id }
        try? save(records, root: root)
    }

    static func clear() {
        guard let root else { return }
        try? FileManager.default.removeItem(at: root)
    }

    static var isEmpty: Bool { load().isEmpty }

    /// Every received file lives under `Shared` in Files, in one subfolder per
    /// sending app when the app is known: `Shared/WeChat`, `Shared/Photos`.
    /// The Open-In menu hands over a bare copied file with no sender, so those
    /// land in `Shared` itself.
    ///
    /// `NSExtensionContext` has no public way to name the hosting app; the
    /// undocumented `_hostBundleIdentifier` property is the only signal, so a
    /// missing or unrecognized value falls back to the bundle ID's last
    /// component rather than failing the share.
    static func folderName(hostBundleID: String?) -> String {
        let known = [
            "com.apple.DocumentsApp": "Files",
            "com.apple.mobilemail": "Mail",
            "com.apple.mobilenotes": "Notes",
            "com.apple.mobilesafari": "Safari",
            "com.apple.mobileslideshow": "Photos",
            "com.atebits.Tweetie2": "X",
            "com.burbn.instagram": "Instagram",
            "com.facebook.Orca": "Messenger",
            "com.sina.weibo": "Weibo",
            "com.tencent.mqq": "QQ",
            "com.tencent.xin": "WeChat",
            "jp.naver.line": "LINE",
            "net.whatsapp.WhatsApp": "WhatsApp",
            "ph.telegra.Telegraph": "Telegram",
        ]
        guard let id = hostBundleID, !id.isEmpty else { return "Shared" }
        if let name = known[id] { return "Shared/\(name)" }
        let last = id.split(separator: ".").last.map(String.init) ?? id
        return last.isEmpty ? "Shared" : "Shared/\(last)"
    }

    private static func save(_ records: [Record], root: URL) throws {
        let url = root.appendingPathComponent("inbox.json")
        try JSONEncoder().encode(records).write(to: url, options: .atomic)
    }
}
