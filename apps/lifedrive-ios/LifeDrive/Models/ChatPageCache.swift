import CryptoKit
import Foundation
import UIKit

struct CachedChatAccount:Codable,Sendable {
    let archive:ChatArchive
    let keyFile:ChatCrypto.KeyFile
    let keyTag:String
    let rows:[ChatSummary]
    let avatars:[String:Data]
    let ownerAvatar:Data?

    init(archive:ChatArchive,keyFile:ChatCrypto.KeyFile,key:SymmetricKey,chats:[ChatSummary]) {
        self.archive=archive;self.keyFile=keyFile;keyTag=ChatPageCache.keyTag(key)
        rows=chats;avatars=chats.first?.senderAvatars ?? [:];ownerAvatar=chats.first?.ownerAvatar
    }
    var key:SymmetricKey? {
        guard let key=ChatKeyStore.load(salt:keyFile.salt),ChatPageCache.keyTag(key)==keyTag else{return nil}
        return key
    }
    var chats:[ChatSummary] {
        rows.map {row in var row=row;row.senderAvatars=avatars;row.ownerAvatar=ownerAvatar;return row}
    }
}

struct CachedLockedChat:Codable,Sendable {
    let archive:ChatArchive
    let keyFile:ChatCrypto.KeyFile
}

struct CachedChatDisplay:Sendable {
    var chats:[ChatSummary]=[]
    var keys:[String:SymmetricKey]=[:]
    var locked:[ChatArchive:ChatCrypto.KeyFile]=[:]
}

struct CachedChatList:Codable,Sendable {
    let archives:[ChatArchive]
    let accounts:[CachedChatAccount]
    let locked:[CachedLockedChat]
    var rowAvatars:[String:UIImage]=[:]
    var display=CachedChatDisplay()
    private enum CodingKeys:String,CodingKey {case archives,accounts,locked}
    func preparedAvatars()->Self {
        var prepared=self
        var display=CachedChatDisplay()
        for account in accounts {
            if let key=account.key {
                display.chats+=account.chats;display.keys[account.archive.path]=key
            } else {display.locked[account.archive]=account.keyFile}
        }
        for account in locked {display.locked[account.archive]=account.keyFile}
        prepared.display=display
        // Keep the initial viewport ready without decoding every contact image.
        let rows=display.chats.sorted{($0.lastTime ?? .distantPast) > ($1.lastTime ?? .distantPast)}
        prepared.rowAvatars=Dictionary(uniqueKeysWithValues:rows.prefix(40).compactMap{chat in
            chat.avatar.flatMap(ChatAvatarImages.image).map{(chat.uniqueID,$0)}
        })
        return prepared
    }
}

struct CachedChatMessages:Codable,Sendable {
    let messages:[ChatMessage]
    let months:[String]
    var position:Int?
    let monthVersions:[String:String]
    init(messages:[ChatMessage],months:[String],position:Int?,monthVersions:[String:String]=[:]) {
        self.messages=messages;self.months=months;self.position=position;self.monthVersions=monthVersions
    }
    private enum CodingKeys:String,CodingKey {case messages,months,position,monthVersions}
    init(from decoder:Decoder) throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        messages=try values.decode([ChatMessage].self,forKey:.messages)
        months=try values.decode([String].self,forKey:.months)
        position=try values.decodeIfPresent(Int.self,forKey:.position)
        monthVersions=try values.decodeIfPresent([String:String].self,forKey:.monthVersions) ?? [:]
    }
    func openingWindow(limit:Int=30)->Self {
        guard messages.count>limit else{return self}
        // IDs are ascending month ordinals. Locate the saved row without
        // scanning the entire history on the main thread.
        var low=0,high=messages.count
        if let position {
            while low<high {let middle=(low+high)/2;if messages[middle].id<position {low=middle+1}else{high=middle}}
        }else{low=messages.count-1}
        let start=min(max(0,low-limit/3),messages.count-limit)
        return Self(messages:Array(messages[start..<start+limit]),months:months,position:position,monthVersions:monthVersions)
    }
}

struct ChatGalleryItem:Identifiable,Sendable {
    let attachment:ChatAttachment
    let archive:ChatArchive
    var id:String {archive.path+"/"+attachment.id}

    private var variant: (family: String, rank: Int) {
        guard archive.isWeChat else { return (id, 0) }
        var path = attachment.relative_path ?? ""
        if path.isEmpty {
            let conversations = [attachment.conversation_id ?? ""] + (attachment.conversation_ids ?? [])
            guard let conversation = conversations.first(where: { !$0.isEmpty }) else { return (id, 0) }
            path = "legacy/" + conversation + "/" + attachment.name
        }
        if attachment.kind == "image", attachment.format == "wechat-dat" {
            for (suffix, rank) in [("_h.dat", 0), ("_t.dat", 2), (".dat", 1)] {
                if path.hasSuffix(suffix) {
                    return (archive.path + "/image/" + String(path.dropLast(suffix.count)), rank)
                }
            }
        }
        if attachment.kind == "video" {
            let ext = (path as NSString).pathExtension
            let suffix = ext.isEmpty ? "" : "." + ext
            let base = String(path.dropLast(suffix.count))
            if base.hasSuffix("_raw") {
                return (archive.path + "/video/" + String(base.dropLast(4)) + suffix, 0)
            }
            return (archive.path + "/video/" + path, 1)
        }
        return (id, 0)
    }

    /// Apply after conversation/deletion filtering, before searching filenames.
    static func preferringOriginals(_ items: [ChatGalleryItem]) -> [ChatGalleryItem] {
        let candidates = items.filter { $0.attachment.kind != "preview" }
        var preferred: [String: (id: String, priority: (Int, Int))] = [:]
        var previews = Set<String>()
        for item in candidates {
            let variant = item.variant
            // A usable thumbnail wins over an original that could not be decoded.
            let priority = (item.attachment.userFile == nil ? 1 : 0, variant.rank)
            if preferred[variant.family].map({ $0.priority <= priority }) != true {
                preferred[variant.family] = (item.id, priority)
            }
            if let original = item.attachment.userFile {
                for preview in [item.attachment.preview, item.attachment.thumbnail].compactMap({ $0 })
                    where preview.id != original.id {
                    previews.insert(item.archive.path + "/" + preview.id)
                }
            }
        }
        var seen = Set<String>()
        return candidates.filter { item in
            preferred[item.variant.family]?.id == item.id &&
            !previews.contains(item.id) &&
            !previews.contains(item.archive.path + "/" + (item.attachment.userFile?.id ?? item.attachment.id)) &&
            seen.insert(item.id).inserted
        }
    }
}

struct CachedGalleryAccount:Codable,Sendable {
    let archive:ChatArchive
    let attachments:[ChatAttachment]
}
struct CachedChatGallery:Codable,Sendable {
    let accounts:[CachedGalleryAccount]
    let items:[ChatGalleryItem]
    private enum CodingKeys:String,CodingKey {case accounts}
    init(accounts:[CachedGalleryAccount]) {
        self.accounts=accounts
        items=accounts.flatMap{account in account.attachments.map{ChatGalleryItem(attachment:$0,archive:account.archive)}}
            .sorted{($0.attachment.time ?? "") > ($1.attachment.time ?? "")}
    }
    init(from decoder:Decoder) throws {
        self.init(accounts:try decoder.container(keyedBy:CodingKeys.self).decode([CachedGalleryAccount].self,forKey:.accounts))
    }
}

/// Parsed pages live in memory; disk snapshots are encrypted with a device-only
/// Keychain key. Account/reset scope is authenticated, and keyed pages include
/// the archive-key fingerprint. No chat text or avatar is written in plaintext.
@MainActor
final class ChatPageCache {
    static let shared=ChatPageCache()
    private final class Box:NSObject {let value:Any;init(_ value:Any){self.value=value}}
    private let memory:NSCache<NSString,Box> = {let cache=NSCache<NSString,Box>();cache.countLimit=48;return cache}()
    private(set) var epoch:UInt64=0
    private var revision:UInt64=0
    private var pageRevisions:[NSString:UInt64]=[:]
    nonisolated static let wrappingAccount="view-cache-wrapping-key-v1"

    nonisolated static func keyTag(_ key:SymmetricKey)->String {
        key.withUnsafeBytes{ChatArchives.hex(SHA256.hash(data:Data($0)))}
    }
    static func scope(_ identity:DeviceIdentity?,generation:UInt64)->String {
        (identity?.cacheIdentity ?? "unpaired")+".g\(generation)"
    }
    private func identifier(_ scope:String,_ name:String)->NSString {"\(epoch):\(scope):\(name)" as NSString}
    func peek<T>(_ type:T.Type,scope:String,name:String)->T? {memory.object(forKey:identifier(scope,name))?.value as? T}

    func load<T:Codable & Sendable>(_ type:T.Type,scope:String,name:String,priority:TaskPriority = .userInitiated) async->T? {
        if let value=peek(type,scope:scope,name:name){return value}
        let expected=epoch
        let id=identifier(scope,name)
        let started=pageRevisions[id]
        let value=await ChatPageFiles.shared.read(type,scope:scope,name:name,epoch:expected,priority:priority)
        guard expected==epoch,!Task.isCancelled else{return nil}
        // A save may finish while the disk snapshot decodes. Never overwrite
        // that newer memory value with the older disk read.
        if let newer=peek(type,scope:scope,name:name){return newer}
        guard pageRevisions[id]==started,let value else{return nil}
        memory.setObject(Box(value),forKey:id);return value
    }
    func save<T:Codable & Sendable>(_ value:T,scope:String,name:String,epoch expected:UInt64) {
        guard expected==epoch else{return}
        memory.setObject(Box(value),forKey:identifier(scope,name))
        revision &+= 1
        let savedRevision=revision
        pageRevisions[identifier(scope,name)]=savedRevision
        Task {await ChatPageFiles.shared.write(value,scope:scope,name:name,epoch:expected,revision:savedRevision)}
    }
    func invalidate()->UInt64 {epoch &+= 1;memory.removeAllObjects();pageRevisions.removeAll();ChatAvatarImages.clear();return epoch}
    func clearFiles(epoch:UInt64) async throws {try await ChatPageFiles.shared.clear(epoch:epoch)}
}

private actor ChatPageFiles {
    static let shared=ChatPageFiles()
    private var epoch:UInt64=0
    private var revisions:[String:UInt64]=[:]
    private let root=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("lifedrive-chat-pages-v1",isDirectory:true)
    private func aad(_ scope:String,_ name:String)->Data {Data("chat-pages-v1:\(scope):\(name)".utf8)}
    private func file(_ scope:String,_ name:String)->URL {
        let hash=ChatArchives.hex(SHA256.hash(data:aad(scope,name)))
        return root.appendingPathComponent(hash+".bin")
    }
    func read<T:Decodable & Sendable>(_ type:T.Type,scope:String,name:String,epoch expected:UInt64,priority:TaskPriority) async->T? {
        guard epoch==expected else{return nil}
        let url=file(scope,name)
        let associatedData=aad(scope,name)
        let value:T?=try? await ChatArchives.background(priority:priority) {
            guard !CacheRetention.expired(url),let key=ChatKeyStore.load(salt:ChatPageCache.wrappingAccount),
                  let data=try? Data(contentsOf:url),let box=try? AES.GCM.SealedBox(combined:data),
                  let plain=try? AES.GCM.open(box,using:key,authenticating:associatedData),
                  let value=try? JSONDecoder().decode(type,from:plain) else{return nil}
            CacheRetention.touch(url)
            if let list=value as? CachedChatList {return list.preparedAvatars() as? T}
            return value
        }
        guard epoch==expected,!Task.isCancelled else{return nil}
        return value
    }
    func write<T:Encodable & Sendable>(_ value:T,scope:String,name:String,epoch expected:UInt64,revision:UInt64) async {
        guard epoch==expected else{return}
        let url=file(scope,name)
        guard revision >= (revisions[url.lastPathComponent] ?? 0) else{return}
        revisions[url.lastPathComponent]=revision
        do {
            let key:SymmetricKey
            if let saved=ChatKeyStore.load(salt:ChatPageCache.wrappingAccount){key=saved}
            else {key=SymmetricKey(size:.bits256);ChatKeyStore.save(key,salt:ChatPageCache.wrappingAccount)}
            let associatedData=aad(scope,name)
            let data=try await ChatArchives.background(priority:.utility) {
                let plain=try JSONEncoder().encode(value)
                return try AES.GCM.seal(plain,using:key,authenticating:associatedData).combined!
            }
            // A newer write or cache clear can run while encoding. Only the
            // latest revision may publish, and a cleared cache stays cleared.
            guard epoch==expected,revisions[url.lastPathComponent]==revision else{return}
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            try data.write(to:url,options:[.atomic,.completeFileProtection])
            await MediaCachePolicy.shared.wrote(Int64(data.count))
        }catch { /* Disposable snapshots must never interrupt browsing. */ }
    }
    func clear(epoch:UInt64) throws {
        self.epoch=epoch
        revisions.removeAll()
        if FileManager.default.fileExists(atPath:root.path){try FileManager.default.removeItem(at:root)}
    }
}
