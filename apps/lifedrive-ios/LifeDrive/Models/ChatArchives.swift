import CommonCrypto
import CryptoKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A chat app whose history can be backed up from a computer into the backup
/// area. The raw value is the persisted folder name, never a localized label.
enum ChatApp: String, CaseIterable, Identifiable {
    case wechat = "WeChat"
    case line = "LINE"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .wechat: return L("WeChat")
        case .line: return L("LINE")
        }
    }


}

/// Confirmed shared intent only; an unavailable node never overwrites it.
struct ChatBackupSummary:Codable {
    let lastBackup:Date?
    let computer:String
    /// One person can back up several WeChat accounts. Names come from each
    /// archive's encrypted index, so only unlocked accounts are listed.
    var accounts:[ChatAccountLabel]?=nil
}

struct ChatAccountLabel:Codable,Hashable {
    let path:String
    let name:String
    let wechatID:String
    var avatar:Data?=nil
    /// The account's name, else its WeChat ID.
    var title:String {name.isEmpty ? wechatID : name}
}

enum ChatBackupCache {
    static func enabled(scope: String, app: String) -> Bool? {
        UserDefaults.standard.object(forKey: "lifedrive.chat-control.\(scope).\(app)") as? Bool
    }
    static func save(_ enabled: Bool, scope: String, app: String) {
        UserDefaults.standard.set(enabled, forKey: "lifedrive.chat-control.\(scope).\(app)")
    }
    static func summary(scope:String,app:String)->ChatBackupSummary? {
        guard let data=UserDefaults.standard.data(forKey:"lifedrive.chat-status.\(scope).\(app)") else{return nil}
        return try? JSONDecoder().decode(ChatBackupSummary.self,from:data)
    }
    static func save(_ summary:ChatBackupSummary,scope:String,app:String) {
        guard let data=try? JSONEncoder().encode(summary) else{return}
        UserDefaults.standard.set(data,forKey:"lifedrive.chat-status.\(scope).\(app)")
    }
}

/// One backed-up account of a chat app: `/<device>/<App>/<account>/`
/// (docs/LIFEDRIVE_WECHAT_INGESTER.md §8a).
struct ChatArchive: Identifiable, Hashable, Codable, Sendable {
    let path: String
    let keyFile: DriveObject
    let index: DriveObject
    var id: String { path }
    var isWeChat: Bool { path.split(separator: "/").dropFirst().first == "WeChat" }
}

/// One conversation as listed in an archive's index.
struct ChatSummary: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let isRoom: Bool
    let lastTime: Date?
    let lastPreview: String
    let messageCount: Int
    /// Month files that exist, newest first.
    let months: [String]
    let archive: ChatArchive
    let avatar: Data?
    var ownerAvatar: Data? = nil
    var senderAvatars: [String: Data] = [:]

    func avatar(for message: ChatMessage) -> Data? {
        if message.fromMe { return ownerAvatar }
        return senderAvatars[message.senderID] ?? (isRoom ? nil : avatar)
    }

    // A page snapshot stores the shared avatar table once per archive.
    private enum CodingKeys:String,CodingKey {
        case id,name,isRoom,lastTime,lastPreview,messageCount,months,archive,avatar
    }

    var uniqueID: String { archive.path + "/" + id }
}

struct ChatMessage: Identifiable, Hashable, Codable, Sendable {
    let id: Int
    let time: Date?
    let fromMe: Bool
    let sender: String
    let type: Int
    let subType: Int
    let text: String
    var senderID: String = ""
    var attachment: ChatAttachment? = nil
    /// The blocks of a WeChat note, in order; nil for every other message.
    /// `text` still holds the note's whole text for search and the chat list.
    var items: [ChatNoteItem]? = nil

    func bubbleText(inGroup:Bool) -> String {
        guard inGroup,type==1,let newline=text.firstIndex(of:"\n") else{return displayText}
        let line=String(text[..<newline]).trimmingCharacters(in:.whitespacesAndNewlines)
        guard line.hasSuffix(":"),line.count<=256 else{return displayText}
        let user=String(line.dropLast())
        let id=ChatArchives.hex(SHA256.hash(data:Data(user.utf8)))
        guard user.hasPrefix("wxid_") || user==sender || id==senderID else{return displayText}
        return String(text[text.index(after:newline)...])
    }

    /// What the bubble shows. Message bodies the ingester keeps as raw XML
    /// (calls, locations, contact cards) are named rather than shown.
    var displayText: String {
        switch type {
        case 1: return text
        case 3: return L("[Photo]")
        case 34: return L("[Voice message]")
        case 43: return L("[Video]")
        case 47: return L("[Sticker]")
        case 49: return text.isEmpty ? L("[Shared item]") : text
        case 50: return L("[Call]")
        case 48: return L("[Location]")
        case 42: return L("[Contact card]")
        default: return text.isEmpty ? L("[Message]") : text
        }
    }

    /// The bubble text with its http(s) links tappable (Android: ChatLinks).
    func linkedBubbleText(inGroup:Bool) -> AttributedString {
        ChatLinks.linked(bubbleText(inGroup:inGroup))
    }
}

/// One block of a WeChat note: text, or a picture, video or file. The
/// attachment is absent when the computer never had the file.
struct ChatNoteItem: Codable, Hashable, Sendable {
    let kind: String
    let text: String?
    let name: String?
    let attachment: ChatAttachment?
}

/// Explicit http(s) URLs in chat text. ASCII URL characters only, so CJK text
/// or punctuation written right after a link is not part of it.
enum ChatLinks {
    private static let pattern=try! NSRegularExpression(pattern:"https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&'()*+,;=%]+",options:.caseInsensitive)

    /// Links longer than this show their start and "…"; the tap opens the whole link.
    static let shownLength=40

    /// text with its http(s) links tappable, long links shortened.
    static func linked(_ text:String) -> AttributedString {
        var result=AttributedString()
        var cursor=text.startIndex
        for range in ranges(in:text) {
            result+=AttributedString(text[cursor..<range.lowerBound])
            let link=String(text[range])
            var shown=AttributedString(shortened(link))
            shown.link=URL(string:link)
            result+=shown
            cursor=range.upperBound
        }
        result+=AttributedString(text[cursor...])
        return result
    }

    static func shortened(_ link:String) -> String {
        link.count>shownLength ? String(link.prefix(shownLength-1))+"…" : link
    }

    static func ranges(in text:String) -> [Range<String.Index>] {
        pattern.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap { match in
            guard var range=Range(match.range,in:text) else{return nil}
            while let last=text[range].last {
                let link=text[range]
                if ".,;:!?'\"".contains(last) || (last==")" && link.filter{$0=="("}.count<link.filter{$0==")"}.count) {
                    range=range.lowerBound..<text.index(before:range.upperBound)
                } else {break}
            }
            return text[range].contains("://") && !text[range].hasSuffix("://") ? range : nil
        }
    }
}

enum ChatArchives {
    /// Keep bulk parsing/crypto off the caller's executor and cancel it when
    /// the chat closes, rather than leaving detached work running afterwards.
    static func background<T:Sendable>(priority:TaskPriority = .userInitiated,
                                       _ operation:@escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let work=Task.detached(priority:priority,operation:operation)
        return try await withTaskCancellationHandler {
            let value=try await work.value
            try Task.checkCancellation()
            return value
        } onCancel: { work.cancel() }
    }

    private static let hexDigits=Array("0123456789abcdef".utf8)
    static func hex<S:Sequence>(_ bytes:S)->String where S.Element==UInt8 {
        var result:[UInt8]=[]
        result.reserveCapacity(bytes.underestimatedCount*2)
        for byte in bytes {result.append(hexDigits[Int(byte >> 4)]);result.append(hexDigits[Int(byte & 15)])}
        return String(decoding:result,as:UTF8.self)
    }

    /// Every `/<device>/<App>/<account>/` that has both key.json and index.json.enc.
    static func archives(for app: ChatApp, in objects: [DriveObject]) -> [ChatArchive] {
        var keys: [String: DriveObject] = [:], indexes: [String: DriveObject] = [:]
        // Views evaluate this on every render over the whole backup listing
        // (13.7k photos on cPhone). Splitting every path took ~140 ms per
        // pass and stalled the chat list; only these two names can match.
        for object in objects where !object.isFolder && (object.path.hasSuffix("/key.json") || object.path.hasSuffix("/index.json.enc")) {
            let parts = object.path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 5, parts[0].isEmpty, parts[2] == app.rawValue else { continue }
            switch parts[4] {
            case "key.json": keys[object.parentPath] = object
            case "index.json.enc": indexes[object.parentPath] = object
            default: break
            }
        }
        return indexes.compactMap { path, index in
            keys[path].map { ChatArchive(path: path, keyFile: $0, index: index) }
        }.sorted { $0.path < $1.path }
    }

    private static func cacheKey(_ object:DriveObject,version:String?) -> DownloadedContentCache.Key {
        let original = DownloadedContentCache.Key.file(object)
        return DownloadedContentCache.Key(scope: original.scope, drive: original.drive, path: original.path,
            version: version.map { "chat-tag:" + $0 } ?? original.version, size: original.size, name: original.name)
    }

    /// A capture can replace metadata between its size lookup and its range
    /// reads. Retry a fresh version and discard a failed cache entry; never
    /// present unauthenticated bytes as a successful archive read.
    static func open(_ object:DriveObject,name:String,key:SymmetricKey,with client:DriveClient,version:String?=nil) async throws -> Data {
        var current=object
        for attempt in 0..<3 {
            let generation=await DownloadedContentCache.shared.generation
            do {
                let bytes=try await read(current,with:client,version:version)
                // Plain async functions inherit the caller's executor; without
                // this hop the decrypt of every chat file ran on the main
                // thread and froze the chat pages while they opened.
                return try await background {try ChatCrypto.open(bytes,name:name,key:key)}
            }
            catch is CancellationError {throw CancellationError()}
            catch {
                await DownloadedContentCache.shared.discard(cacheKey(current,version:version),generation:generation)
                guard attempt<2,let refreshed=try await client.backupObject(at:object.path) else {throw error}
                current=refreshed
            }
        }
        throw CancellationError()
    }

    static func read(_ object: DriveObject, with client: DriveClient, version: String? = nil) async throws -> Data {
        guard object.size >= 0, object.size <= Int64(Int.max) else { throw HouseholdError(L("Invalid file range.")) }
        let cache = DownloadedContentCache.shared
        let key = cacheKey(object,version:version)
        let cacheable = !object.contentID.isEmpty || version != nil
        let lease = await cache.lease(key)
        defer { withExtendedLifetime(lease) {} }
        if cacheable, object.size > 0, let cached = await cache.read(key, offset: 0, count: Int(object.size)), Int64(cached.count) == object.size {
            return cached
        }
        let generation = await cache.generation
        let data = try await client.readContents(object)
        try Task.checkCancellation()
        guard key.scope == HouseholdStore.cacheKey("media") else { throw CancellationError() }
        if cacheable { await cache.write(data, key: key, offset: 0, generation: generation) }
        return data
    }

    /// The index's rows, with the avatars this phone already holds. The avatar
    /// file is one object of about 12 MB, sent whole when any avatar changes;
    /// waiting for it kept new chats off the screen on a slow link, so callers
    /// show these rows first and read it with loadAvatars afterwards.
    static func loadSummaries(from data:Data,archive:ChatArchive,client:DriveClient,avatars:[String:Data]) async throws->[ChatSummary] {
        let cutoffs=try await ChatDeletions.read(archive.path,client:client)
        return try await background {
            try summaries(from:data,archive:archive,avatars:avatars).filter {row in
                let cutoff=cutoffs[row.id] ?? 0
                return cutoff==0 || (row.lastTime?.timeIntervalSince1970 ?? 0)>Double(cutoff)
            }
        }
    }

    /// The avatar file this index names; nil for an index without one, whose
    /// avatars, if any, are its own.
    static func loadAvatars(from data:Data,archive:ChatArchive,key:SymmetricKey,client:DriveClient) async throws->[String:Data]? {
        struct Reference:Decodable{let avatars_file:String?;let avatars_tag:String?}
        let reference=try await background {try JSONDecoder().decode(Reference.self,from:data)}
        guard let file=reference.avatars_file else{return nil}
        guard file=="avatars.json",let object=try await client.backupObject(at:archive.path+"/"+file+".enc") else{throw HouseholdError(L("This file is not in the backup yet."))}
        let bytes=try await open(object,name:file,key:key,with:client,version:reference.avatars_tag)
        return try await background {
            struct Images:Decodable{let version:Int;let avatars:[String:Data]}
            let images=try JSONDecoder().decode(Images.self,from:bytes)
            guard images.version==1 else{throw HouseholdError(L("Unsupported backup format"))}
            return images.avatars
        }
    }

    static func summaries(from data: Data, archive: ChatArchive,avatars held:[String:Data]=[:]) throws -> [ChatSummary] {
        let index = try JSONDecoder().decode(IndexFile.self, from: data)
        let avatars = index.avatars ?? held
        let dates = DateParser()
        return index.conversations.map {
            ChatSummary(id: $0.id, name: $0.name, isRoom: $0.is_room ?? false, lastTime: dates.date($0.last_time),
                        lastPreview: $0.last_preview ?? "", messageCount: $0.messages ?? 0,
                        months: ($0.months ?? []).sorted(by: >), archive: archive,
                        avatar: avatars[$0.id] ?? $0.avatar,
                        ownerAvatar: index.owner_id.flatMap { avatars[$0] }, senderAvatars: avatars)
        }
    }

    /// The month file's path relative to its archive, which is also its
    /// associated data.
    static func monthName(_ chat: ChatSummary, month: String) -> String {
        "chats/" + chat.id + "/" + month + ".json"
    }

    static func messages(from data: Data, startingAt base: Int) throws -> [ChatMessage] {
        let dates = DateParser()
        return try JSONDecoder().decode(MonthFile.self, from: data).messages.enumerated().map { offset, row in
            try Task.checkCancellation()
            return message(row,id:base+offset,dates:dates)
        }
    }

    static func messageBase(_ month:String)->Int {(Int(month.replacingOccurrences(of:"-",with:"")) ?? 0)*1_000_000}

    /// Skip older rows without decoding their fields or attachments. IDs retain
    /// their original month ordinal when the full month arrives in background.
    static func latestMessages(from data:Data,startingAt base:Int,limit:Int=30) throws->[ChatMessage] {
        let decoder=JSONDecoder()
        decoder.userInfo[windowLimitKey]=max(1,limit)
        let window=try decoder.decode(MonthWindow.self,from:data)
        let dates=DateParser()
        return try window.rows.enumerated().map{offset,row in
            try Task.checkCancellation()
            return message(row,id:base+window.start+offset,dates:dates)
        }
    }

    private static func message(_ row:MonthFile.Row,id:Int,dates:DateParser)->ChatMessage {
        if row.type==49,let attachment=row.attachment,attachment.kind=="file",let title=row.text,
           !(title as NSString).pathExtension.isEmpty,attachment.original_name==nil {
            attachment.name=(title.replacingOccurrences(of:"\\",with:"/") as NSString).lastPathComponent
        }
        return ChatMessage(id:id,time:dates.date(row.time),fromMe:row.from_me ?? false,sender:row.sender ?? "",
                           type:row.type ?? 1,subType:row.sub_type ?? 0,text:row.text ?? "",senderID:row.sender_id ?? "",attachment:row.attachment,
                           items:row.items?.isEmpty == false ? row.items : nil)
    }

    private static let windowLimitKey=CodingUserInfoKey(rawValue:"chat-opening-limit")!
    private struct MonthWindow:Decodable {
        let start:Int
        let rows:[MonthFile.Row]
        private enum CodingKeys:String,CodingKey {case messages}
        init(from decoder:Decoder) throws {
            let container=try decoder.container(keyedBy:CodingKeys.self)
            var messages=try container.nestedUnkeyedContainer(forKey:.messages)
            guard let count=messages.count else {
                throw DecodingError.dataCorrupted(.init(codingPath:decoder.codingPath,debugDescription:"Missing message count"))
            }
            start=max(0,count-(decoder.userInfo[windowLimitKey] as? Int ?? 30))
            while messages.currentIndex<start {
                try Task.checkCancellation()
                _=try messages.superDecoder()
            }
            var rows:[MonthFile.Row]=[]
            while !messages.isAtEnd {try Task.checkCancellation();rows.append(try messages.decode(MonthFile.Row.self))}
            self.rows=rows
        }
    }

    /// Go writes RFC 3339 with or without fractional seconds.
    private struct DateParser {
        let precise = ISO8601DateFormatter()
        let normal = ISO8601DateFormatter()
        init() { precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
        func date(_ text: String?) -> Date? {
            guard let text else { return nil }
            return normal.date(from: text) ?? precise.date(from: text)
        }
    }

    /// The account an archive belongs to, as its encrypted index names it.
    /// Archives written before the index carried it return nil.
    static func accountLabel(from data:Data,archive:ChatArchive) throws -> ChatAccountLabel? {
        struct Owner:Decodable{let owner_name:String?;let owner_wechat_id:String?;let owner_avatar:Data?}
        let owner=try JSONDecoder().decode(Owner.self,from:data)
        guard let id=owner.owner_wechat_id,!id.isEmpty else{return nil}
        return ChatAccountLabel(path:archive.path,name:owner.owner_name ?? "",wechatID:id,avatar:owner.owner_avatar)
    }

    private struct IndexFile: Decodable {
        let conversations: [Conversation]
        let owner_id: String?
        let avatars: [String: Data]?
        struct Conversation: Decodable {
            let id: String
            let name: String
            let is_room: Bool?
            let last_time: String?
            let last_preview: String?
            let messages: Int?
            let months: [String]?
            let avatar: Data?
        }
    }

    private struct MonthFile: Decodable {
        let messages: [Row]
        struct Row: Decodable {
            let time: String?
            let from_me: Bool?
            let sender: String?
            let sender_id: String?
            let type: Int?
            let sub_type: Int?
            let text: String?
            let attachment: ChatAttachment?
            let items: [ChatNoteItem]?
        }
    }
}

struct ChatAttachmentPart: Codable, Hashable, Sendable {
    let file: String
    let offset: Int64
    let size: Int
}

final class ChatAttachment: Codable, Hashable, @unchecked Sendable, Identifiable {
    let id: String
    var name: String
    let kind: String
    let format: String
    let original_name:String?
    let original_extension:String?
    let mime_type:String?
    let size: Int64
    let sha256: String
    let parts: [ChatAttachmentPart]
    let conversation_id: String?
    let conversation_ids: [String]?
	let conversation_times: [String:Int64]?
    let time: String?
    let preview: ChatAttachment?
    let thumbnail: ChatAttachment?
    let relative_path: String?
    var weChatThumbnail: ChatAttachment? {
        if let thumbnail { return thumbnail }
        // Older archives used the decoded thumbnail as the main attachment
        // when WeChat had saved only the small source image.
        if format == "wechat-dat", (relative_path ?? name).hasSuffix("_t.dat") { return preview }
        return nil
    }
    /// Decoded photos are the normal user-facing files. Raw WeChat containers
    /// stay in the backup and never enter the viewer or share sheet.
    var userFile:ChatAttachment? {format=="wechat-dat" ? preview : self}
    var userName:String {userFile?.displayName ?? L("[Photo]")}
    var userDetails:String {
        guard let file=userFile else{return L("Attachment unavailable for this message")}
        return file.fileExtension.uppercased()+" · "+ByteCountFormatter.string(fromByteCount:file.size,countStyle:.file)
    }
    var isImage: Bool { ["jpg", "jpeg", "png", "gif", "webp", "heic"].contains(format.lowercased()) }
    var fileExtension:String {
        let value=original_extension ?? (format=="wechat-dat" ? "dat" : (displayName as NSString).pathExtension.isEmpty ? format : (displayName as NSString).pathExtension)
        return value.lowercased().filter{$0.isASCII && ($0.isLetter || $0.isNumber)}
    }
    var displayName:String {original_name.flatMap{$0.isEmpty ? nil : $0} ?? name}
    var fileName:String {
        let base=(displayName.replacingOccurrences(of:"\\",with:"/") as NSString).lastPathComponent
        let safe=base.isEmpty || base=="." || base==".." ? "attachment" : base
        guard !fileExtension.isEmpty else{return safe}
        return (safe as NSString).deletingPathExtension+"."+fileExtension
    }
    var contentType:UTType {
        if format=="wechat-dat" {return .data}
        if let mime_type,mime_type != "application/octet-stream",let type=UTType(mimeType:mime_type){return type}
        return UTType(filenameExtension:fileExtension) ?? .data
    }
    static func == (lhs: ChatAttachment, rhs: ChatAttachment) -> Bool {
        lhs.id == rhs.id && lhs.sha256 == rhs.sha256 && lhs.thumbnail?.sha256 == rhs.thumbnail?.sha256
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(sha256) }
}

struct ChatAttachmentCatalog: Codable, Sendable {
    let version: Int
    let attachments: [ChatAttachment]
}

/// The same packs serve many files. Coalesce concurrent reads and keep a small
/// memory cache; only encrypted packs and protected, checksum-verified restores
/// enter the existing disposable content cache.
actor ChatAttachmentFiles {
    static let shared = ChatAttachmentFiles()
    private let packs: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>(); cache.totalCostLimit = 64 * 1024 * 1024; return cache
    }()
    private var reading: [String: Task<Data, Error>] = [:]
    private var restoring: [String: Task<URL, Error>] = [:]
    private let covers: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    private func cacheKey(_ item: ChatAttachment, archive: ChatArchive) -> DownloadedContentCache.Key {
        DownloadedContentCache.Key(scope: HouseholdStore.cacheKey("media"), drive: "chat",
            path: archive.path + "/" + item.id, version: item.sha256, size: item.size, name: item.name)
    }

    func cover(_ item: ChatAttachment, archive: ChatArchive, key: SymmetricKey, client: DriveClient) async throws -> UIImage? {
        let cache = DownloadedContentCache.shared
        let generation = await cache.generation
        // The original replaces the compressed preview as soon as it is local.
        if let original = item.userFile, original.isImage,
           let image = try await coverFile(original, archive: archive, key: key, client: client, generation: generation, download: false) {
            return image
        }
        if archive.isWeChat {
            guard let thumbnail = item.weChatThumbnail, thumbnail.isImage else { return nil }
            return try await coverFile(thumbnail, archive: archive, key: key, client: client, generation: generation,
                                       download: true, preserveSize: true)
        }
        guard let preview = item.preview, preview.isImage else { return nil }
        return try await coverFile(preview, archive: archive, key: key, client: client, generation: generation, download: true)
    }

    private func coverFile(_ item: ChatAttachment, archive: ChatArchive, key: SymmetricKey, client: DriveClient,
                           generation: UInt64, download: Bool, preserveSize: Bool = false) async throws -> UIImage? {
        let cache = DownloadedContentCache.shared
        let entry = cacheKey(item, archive: archive)
        let id = "\(entry.scope):\(generation):\(entry.path):\(entry.version):\(preserveSize)" as NSString
        try Task.checkCancellation()
        if let image = covers.object(forKey: id) { return image }
        let lease = await cache.lease(entry)
        defer { withExtendedLifetime(lease) {} }
        let url: URL
        if let local = await cache.verifiedFile(entry, checksum: item.sha256) {
            url = local
        } else {
            guard download else { return nil }
            // Rows briefly visible during a fling need no transfer.
            try await Task.sleep(for: .milliseconds(150))
            url = try await file(item, archive: archive, key: key, client: client)
        }
        try Task.checkCancellation()
        guard entry.scope == HouseholdStore.cacheKey("media"), await cache.generation == generation else { return nil }
        if let image = covers.object(forKey: id) { return image }
        if preserveSize {
            guard let decoded = UIImage(contentsOfFile: url.path) else { return nil }
            let image = decoded.preparingForDisplay() ?? decoded
            covers.setObject(image, forKey: id, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
            return image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 540,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: pixels)
        covers.setObject(image, forKey: id, cost: pixels.bytesPerRow * pixels.height)
        return image
    }

    func file(_ item: ChatAttachment, archive: ChatArchive, key: SymmetricKey, client: DriveClient, progress:(@Sendable(Int64,Int64)->Void)?=nil) async throws -> URL {
        let cache = DownloadedContentCache.shared
        let cacheKey = cacheKey(item, archive: archive)
        let generation = await cache.generation
        let fingerprint = key.withUnsafeBytes { ChatArchives.hex(SHA256.hash(data: Data($0))) }
        let token = cacheKey.scope + ":\(generation):" + archive.path + ":" + fingerprint + ":" + item.id + ":" + item.sha256
        if let task = restoring[token] {let file=try await task.value;progress?(item.size,item.size);return try namedFile(file,item:item)}
        if let file = await cache.verifiedFile(cacheKey, checksum: item.sha256) {progress?(item.size,item.size);return try namedFile(file,item:item)}
        let task = Task<URL, Error> {
            guard item.size >= 0 else { throw HouseholdError(L("Invalid file range.")) }
            let lease = await cache.lease(cacheKey)
            defer { withExtendedLifetime(lease) {} }
            var hash = SHA256(), offset: Int64 = 0
            progress?(0,item.size)
            do {
                for part in item.parts {
                    try Task.checkCancellation()
                    guard part.offset >= 0, part.size > 0,
                          part.file.hasPrefix("media/"), part.file.hasSuffix(".bin"),
                          part.file.count == 74,
                          part.file.dropFirst(6).dropLast(4).allSatisfy({ "0123456789abcdef".contains($0) }) else {
                        throw HouseholdError(L("Invalid file range."))
                    }
                    let body = try await self.pack(part.file, archive: archive, key: key, client: client, scope: token)
                    guard part.offset <= Int64(body.count), Int64(part.size) <= Int64(body.count) - part.offset,
                          offset <= item.size, Int64(part.size) <= item.size - offset else { throw HouseholdError(L("Invalid file range.")) }
                    let bytes = body.subdata(in: Int(part.offset)..<Int(part.offset) + part.size)
                    hash.update(data: bytes)
                    guard cacheKey.scope == HouseholdStore.cacheKey("media"),await cache.generation==generation else { throw CancellationError() }
                    await cache.write(bytes, key: cacheKey, offset: offset, generation: generation)
                    offset += Int64(bytes.count)
                    progress?(offset,item.size)
                }
                if item.size == 0 { await cache.write(Data(), key: cacheKey, offset: 0, generation: generation) }
                guard offset == item.size, ChatArchives.hex(hash.finalize()) == item.sha256 else {
                    throw HouseholdError(L("This attachment could not be verified. Download it again."))
                }
                let verified=try await cache.markVerified(cacheKey, checksum: item.sha256, generation: generation)
                return verified
            } catch { await cache.discard(cacheKey,generation:generation); throw error }
        }
        restoring[token] = task
        do { let file = try await task.value; restoring[token] = nil; return try namedFile(file,item:item) }
        catch { restoring[token] = nil; throw error }
    }

    /// Preserve the document's name and extension for Quick Look and other
    /// apps. The alias shares the protected, checksum-verified cache entry.
    private func namedFile(_ payload:URL,item:ChatAttachment) throws -> URL {
        var name=item.fileName
        if name.isEmpty || name=="." || name==".." {name="attachment"}
        if (name as NSString).pathExtension.isEmpty, !item.format.isEmpty,
           item.format.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber)}) {name += "."+item.format}
        let directory=payload.deletingLastPathComponent().appendingPathComponent("original",isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
        let url=directory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath:url.path) {
            do {try FileManager.default.linkItem(at:payload,to:url)}
            catch {try FileManager.default.copyItem(at:payload,to:url)}
        }
        return url
    }

    func leaseForFile(_ file:URL) async -> MediaCacheLease {
        let parent=file.deletingLastPathComponent()
        return await MediaCachePolicy.shared.lease(parent.lastPathComponent=="original" ? parent.deletingLastPathComponent() : parent)
    }

    private func pack(_ name: String, archive: ChatArchive, key: SymmetricKey, client: DriveClient, scope: String) async throws -> Data {
        // The scope excludes the individual file so neighboring attachments
        // reuse their shared pack, while identity/key/cache resets stay isolated.
        let sharedScope = scope.components(separatedBy: ":").dropLast(2).joined(separator: ":")
        let token = sharedScope + ":" + name
        if let body = packs.object(forKey: token as NSString) { return body as Data }
        if let task = reading[token] { return try await task.value }
        let task = Task<Data, Error> {
            guard let object = try await client.backupObject(at: archive.path + "/" + name + ".enc") else {
                throw HouseholdError(L("This file is not in the backup yet."))
            }
            return try await ChatArchives.open(object,name:name,key:key,with:client,version:name)
        }
        reading[token] = task
        do { let body = try await task.value; reading[token] = nil; packs.setObject(body as NSData, forKey: token as NSString, cost: body.count); return body }
        catch { reading[token] = nil; throw error }
    }
}

/// Chat archives are encrypted on the computer with a key derived from the
/// chat-backup password (§8a). The node only ever holds ciphertext.
enum ChatCrypto {
    private static let magic = Data("LPC1".utf8)
    private static let checkText = Data("lepan chat archive".utf8)

    struct KeyFile: Codable, Sendable {
        let version: Int
        let kdf: String
        let iterations: Int
        let salt: String
        let check: String
    }

    static func keyFile(_ data: Data) throws -> KeyFile {
        let file = try JSONDecoder().decode(KeyFile.self, from: data)
        guard file.version == 1, file.kdf == "pbkdf2-sha256", file.iterations >= 100_000,
              let salt = Data(base64Encoded: file.salt), salt.count >= 16 else {
            throw HouseholdError(L("This chat backup uses a format this app does not support. Update LePan."))
        }
        return file
    }

    /// Derives and checks the key; nil means the password is wrong.
    static func key(password: String, for file: KeyFile) -> SymmetricKey? {
        guard let salt = Data(base64Encoded: file.salt), let check = Data(base64Encoded: file.check) else { return nil }
        var derived = Data(count: 32)
        let password = Data(password.utf8)
        let status = derived.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(file.iterations),
                                         out.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        let key = SymmetricKey(data: derived)
        guard (try? open(check, name: "key-check", key: key)) == checkText else { return nil }
        return key
    }

    /// `"LPC1" ‖ nonce ‖ ciphertext ‖ tag`, bound to the file's relative name.
    static func open(_ data: Data, name: String, key: SymmetricKey) throws -> Data {
        guard data.count > magic.count + 28, data.prefix(magic.count) == magic else {
            throw HouseholdError(L("This chat backup file is damaged."))
        }
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(magic.count))
        do { return try AES.GCM.open(box, using: key, authenticating: Data(name.utf8)) }
        catch { throw HouseholdError(L("This chat backup file is damaged.")) }
    }
}

/// Derived chat keys, one per archive salt, kept only on this device.
enum ChatKeyStore {
    private static let service = "uk.inoku.lifedrive.chat-keys"

    static func load(salt: String) -> SymmetricKey? {
        var result: CFTypeRef?
        guard SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                   kSecAttrAccount: salt, kSecReturnData: true] as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    static func save(_ key: SymmetricKey, salt: String) {
        let data = key.withUnsafeBytes { Data($0) }
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: salt]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func forget() { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary) }
}

/// Account-wide deletion times; message keys and plaintext never leave the phone.
enum ChatDeletions {
    private static let lock = NSLock()
    private static var cache: [String: [String: Int64]] = [:]
    private static func key(_ archive:String)->String {HouseholdStore.cacheKey("chat-deletions:"+archive)}
    /// The list evaluates this for every row on every body update; the reads
    /// are memoized so scrolling never pays for them again.
    static func cached(_ archive:String)->[String:Int64] {
        lock.lock()
        if let hit = cache[archive] { lock.unlock(); return hit }
        lock.unlock()
        let value = (UserDefaults.standard.dictionary(forKey:key(archive)) ?? [:]).compactMapValues {($0 as? NSNumber)?.int64Value}
        lock.lock(); cache[archive] = value; lock.unlock()
        return value
    }
    static func allows(_ archive:String,_ id:String,_ time:Date?)->Bool {
        let cutoff=cached(archive)[id] ?? 0
        return cutoff==0 || (time?.timeIntervalSince1970 ?? 0)>Double(cutoff)
    }
    static func read(_ archive:String,client:DriveClient) async throws->[String:Int64] {
        guard archive.split(separator:"/").dropFirst().first=="WeChat" else{return [:]}
        let scope=key(archive)
        do {
            let result=try await client.householdCall("chat.deletions",["archive":archive,"storage_area":"backups"])
            guard scope==key(archive) else{throw CancellationError()}
            let cutoffs=(result["cutoffs"]?.mapValue ?? [:]).compactMapValues{$0.intValue}
            UserDefaults.standard.set(cutoffs,forKey:scope)
            lock.lock(); cache[archive] = cutoffs; lock.unlock()
            return cutoffs
        }catch {
            if error.localizedDescription.contains("not available in household mode"){return [:]}
            throw error
        }
    }
    static func delete(_ chat:ChatSummary,client:DriveClient) async throws {
        let scope=key(chat.archive.path)
        let result=try await client.householdCall("chat.delete",["archive":chat.archive.path,"chat_id":chat.id,"storage_area":"backups","operation_id":UUID().uuidString])
        guard scope==key(chat.archive.path),let cutoff=result["cutoff"]?.intValue else{throw CancellationError()}
        var values=cached(chat.archive.path);values[chat.id]=max(values[chat.id] ?? 0,cutoff)
        UserDefaults.standard.set(values,forKey:scope)
        lock.lock(); cache[chat.archive.path] = values; lock.unlock()
    }
    static func allows(_ attachment:ChatAttachment,archive:String,conversation:String?=nil)->Bool {
        let cutoffs=cached(archive)
        let ids=conversation.map{[$0]} ?? ([attachment.conversation_id ?? ""]+(attachment.conversation_ids ?? []))
        return ids.filter{!$0.isEmpty}.isEmpty || ids.contains {id in
            let cutoff=cutoffs[id] ?? 0
            return cutoff==0 || Double(attachment.conversation_times?[id] ?? 0)>Double(cutoff)
        }
    }
}
