#if DEBUG
import Foundation
import CryptoKit
import UIKit
import QuickLook
import QuickLookThumbnailing

/// Explicit, on-device integration check. Reports counts only, never chat text or credentials.
enum WeChatBackupCheck {
    private struct DocumentSelection:Decodable {
        let salt:String
        let presentation:ChatAttachment
        let original:ChatAttachment?
    }
    static func run(identity: DeviceIdentity, mode: String) async {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let report = documents.appendingPathComponent("wechat-backup-check-\(mode).json")
        let passwordFile = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wechat-backup-check-password")
        var result: [String: Any] = ["mode": mode, "status": "running"]
        func save() {
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: report, options: [.atomic])
            }
        }
        save()
        let client = DriveClient(identity: identity, backups: true)
        do {
            if mode == "off" || mode == "on" {
                let enabled = mode == "on"
                try await client.setChatBackup(enabled, app: "WeChat")
                var confirmed = false
                for _ in 0..<30 {
                    if let data = try await client.chatBackupJSON(app: "WeChat", name: "control"),
                       let control = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       control["version"] as? Int == 1, control["backup"] as? Bool == enabled {
                        confirmed = true
                        break
                    }
                    try await Task.sleep(for: .seconds(2))
                }
                guard confirmed else { throw HouseholdError("Control readback did not confirm the requested switch state.") }
                result["backup"] = enabled
            } else if mode == "documents" {
                result["phase"]="reading_attachment_catalog";save()
                let selectionURL=fm.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("wechat-document-check.json")
                defer{try? fm.removeItem(at:selectionURL)}
                let selection:DocumentSelection? = fm.fileExists(atPath:selectionURL.path) ? try JSONDecoder().decode(DocumentSelection.self,from:Data(contentsOf:selectionURL)) : nil
                let objects=try await client.chatArchiveObjects(app:ChatApp.wechat.rawValue)
                var checked=false
                for archive in ChatArchives.archives(for:.wechat,in:objects) {
                    let kf=try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile,with:client))
                    guard let key=ChatKeyStore.load(salt:kf.salt) else{continue}
                    let items:[ChatAttachment]
                    if let selection {
                        guard selection.salt==kf.salt else{continue}
                        items=[selection.presentation]+(selection.original.map{[$0]} ?? [])
                    }else{
                        guard let object=try await client.backupObject(at:archive.path+"/attachments.json.enc") else{continue}
                        let bytes=try await ChatArchives.open(object,name:"attachments.json",key:key,with:client)
                        items=try await Task.detached(priority:.userInitiated){try JSONDecoder().decode(ChatAttachmentCatalog.self,from:bytes).attachments}.value
                    }
                    guard let item=items.filter({["ppt","pptx"].contains($0.format)}).min(by:{$0.size<$1.size}) else{continue}
                    result["phase"]="restoring_presentation";save()
                    let url=try await ChatAttachmentFiles.shared.file(item,archive:archive,key:key,client:client)
                    result["presentation_bytes"]=item.size
                    result["presentation_extension"]=url.pathExtension
                    result["presentation_content_type"]=item.contentType.identifier
                    result["presentation_mime_type"]=item.contentType.preferredMIMEType ?? ""
                    guard url.lastPathComponent==item.fileName,
                          item.contentType.preferredMIMEType=="application/vnd.openxmlformats-officedocument.presentationml.presentation" || item.contentType.preferredMIMEType=="application/vnd.ms-powerpoint" else {
                        throw HouseholdError("The restored presentation lost its original filename or file type.")
                    }
                    let canPreview = await MainActor.run { QLPreviewController.canPreview(url as NSURL) }
                    guard canPreview else { throw HouseholdError("The restored presentation is not recognized by Quick Look.") }
                    result["phase"]="rendering_presentation";save()
                    let request=QLThumbnailGenerator.Request(fileAt:url,size:CGSize(width:360,height:480),scale:1,representationTypes:.thumbnail)
                    let rendered=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<Bool,Error>) in
                        QLThumbnailGenerator.shared.generateBestRepresentation(for:request){representation,error in
                            if let representation {continuation.resume(returning:representation.cgImage.width>1 && representation.cgImage.height>1)}
                            else{continuation.resume(throwing:error ?? HouseholdError("The presentation could not be rendered."))}
                        }
                    }
                    guard rendered else{throw HouseholdError("The presentation preview is empty.")}
                    result["presentation_rendered"]=true
                    if let original=items.filter({$0.format=="wechat-dat" && $0.preview != nil}).min(by:{$0.size<$1.size}) {
                        result["phase"]="opening_decoded_photo";save()
                        guard let image=original.userFile,image.isImage,image.format != "wechat-dat" else{throw HouseholdError("The photo still points to a raw WeChat container.")}
                        let file=try await ChatAttachmentFiles.shared.file(image,archive:archive,key:key,client:client)
                        guard UIImage(contentsOfFile:file.path) != nil else{throw HouseholdError("The restored photo could not be rendered.")}
                        result["decoded_photo_rendered"]=true
                        result["decoded_photo_extension"]=file.pathExtension
                        result["decoded_photo_mime_type"]=image.contentType.preferredMIMEType ?? ""
                        result["raw_container_download_requested"]=false
                    }
                    checked=true;break
                }
                guard checked else{throw HouseholdError("No backed-up presentation was available.")}
            } else if mode == "attachments" {
                // Operational read-back through the app's actual crypto,
                // attachment restorer, image decoder, and persistent cache.
                result["phase"]="discovering_archives";save()
                let objects = try await client.chatArchiveObjects(app: ChatApp.wechat.rawValue)
                let archives = ChatArchives.archives(for: .wechat, in: objects)
                var restored = Set<String>(), images = 0, cached = 0, months = 0
                for archive in archives {
                    result["phase"]="reading_archive_index";save()
                    let file = try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile,with:client))
                    guard let key = ChatKeyStore.load(salt:file.salt) else { continue }
                    let index = try await ChatArchives.open(archive.index,name:"index.json",key:key,with:client)
                    let chats = try await ChatArchives.loadSummaries(from:index,archive:archive,client:client,avatars:[:])
                        .sorted { ($0.lastTime ?? .distantPast) > ($1.lastTime ?? .distantPast) }
                    for chat in chats.prefix(30) {
                        guard let month=chat.months.first else {continue}
                        let name=ChatArchives.monthName(chat,month:month)
                        result["phase"]="reading_chat_month";save()
                        guard let object=try await client.backupObject(at:archive.path+"/"+name+".enc") else {continue}
                        let plain=try await ChatArchives.open(object,name:name,key:key,with:client)
                        months+=1
                        let messages=try ChatArchives.messages(from:plain,startingAt:0)
                        for message in messages.reversed() {
                            guard let original=message.attachment, !restored.contains(original.kind) else{continue}
                            let item=original.preview ?? original
                            guard item.size<20*1024*1024 else{continue}
                            result["phase"]="restoring_attachment";result["current_kind"]=original.kind;save()
                            let url=try await ChatAttachmentFiles.shared.file(item,archive:archive,key:key,client:client)
                            let before=try fm.attributesOfItem(atPath:url.path)[.modificationDate] as? Date
                            let again=try await ChatAttachmentFiles.shared.file(item,archive:archive,key:key,client:client)
                            let after=try fm.attributesOfItem(atPath:again.path)[.modificationDate] as? Date
                            guard url==again, before==after else{throw HouseholdError("Attachment cache was not reused.")}
                            cached+=1
                            if item.isImage {
                                guard UIImage(contentsOfFile:url.path) != nil else{throw HouseholdError("Backed-up image did not decode.")}
                                images+=1
                            }
                            restored.insert(original.kind)
                            result["attachment_kinds_restored"]=restored.sorted();result["images_decoded"]=images;result["persistent_cache_reused"]=cached;save()
                            if restored.count>=3 {break}
                        }
                        if restored.count>=3 {break}
                    }
                    if restored.count>=3 {break}
                }
                guard !restored.isEmpty, images>0 else {throw HouseholdError("No viewable backed-up attachment was read.")}
                result["attachment_kinds_restored"]=restored.sorted()
                result["images_decoded"]=images
                result["persistent_cache_reused"]=cached
                result["chat_months_read"]=months
            } else if mode == "verify" {
                defer { try? fm.removeItem(at: passwordFile) }
                let password = try String(contentsOf: passwordFile, encoding: .utf8)
                    .components(separatedBy: "\n")[0].trimmingCharacters(in: .newlines)
                let objects = try await client.list(requireComplete: true)
                let archives = ChatArchives.archives(for: .wechat, in: objects)
                guard !archives.isEmpty else { throw HouseholdError("No WeChat archive was listed.") }
                var conversations = 0, indexedMessages = 0, readMessages = 0, monthsRead = 0
                var rejectedWrongPassword = true, rejectedWrongPath = true, rejectedTampering = true
                for archive in archives {
                    let file = try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile, with: client))
                    guard let key = ChatCrypto.key(password: password, for: file) else {
                        throw HouseholdError("The configured archive password did not unlock the backup.")
                    }
                    rejectedWrongPassword = rejectedWrongPassword && ChatCrypto.key(password: password + UUID().uuidString, for: file) == nil
                    let sealed = try await ChatArchives.read(archive.index, with: client)
                    rejectedWrongPath = rejectedWrongPath && (try? ChatCrypto.open(sealed, name: "wrong-index.json", key: key)) == nil
                    var tampered = sealed
                    if !tampered.isEmpty { tampered[tampered.count - 1] ^= 1 }
                    rejectedTampering = rejectedTampering && (try? ChatCrypto.open(tampered, name: "index.json", key: key)) == nil
                    let index = try ChatCrypto.open(sealed, name: "index.json", key: key)
                    let chats = try ChatArchives.summaries(from: index, archive: archive)
                    conversations += chats.count
                    indexedMessages += chats.reduce(0) { $0 + $1.messageCount }
                    // Exercise newest and earlier-month reads using the reader's own parsing and crypto.
                    let samples = chats.sorted { $0.months.count > $1.months.count }.prefix(3)
                    for chat in samples {
                        for month in chat.months.prefix(2) {
                            let name = ChatArchives.monthName(chat, month: month)
                            guard let object = objects.first(where: { $0.path == archive.path + "/" + name + ".enc" }) else {
                                throw HouseholdError("A listed conversation month is missing from the backup.")
                            }
                            let plain = try await ChatArchives.open(object,name:name,key:key,with:client)
                            readMessages += try ChatArchives.messages(from: plain, startingAt: 0).count
                            monthsRead += 1
                        }
                    }
                    ChatKeyStore.save(key, salt: file.salt)
                    guard ChatKeyStore.load(salt: file.salt) != nil else { throw HouseholdError("Archive key was not retained in Keychain.") }
                }
                guard let statusData = try await client.chatBackupJSON(app: "WeChat", name: "status"),
                      let status = try JSONSerialization.jsonObject(with: statusData) as? [String: Any],
                      status["version"] as? Int == 1, status["last_backup"] as? String != nil,
                      conversations > 0, readMessages > 0, monthsRead > 1,
                      rejectedWrongPassword, rejectedWrongPath, rejectedTampering else {
                    throw HouseholdError("Archive content, status, or encryption checks did not pass.")
                }
                result["archives"] = archives.count
                result["conversations"] = conversations
                result["indexed_messages"] = indexedMessages
                result["sample_messages_read"] = readMessages
                result["months_read"] = monthsRead
                result["wrong_password_rejected"] = rejectedWrongPassword
                result["wrong_path_rejected"] = rejectedWrongPath
                result["tampering_rejected"] = rejectedTampering
                result["keychain_retained"] = true
                result["last_backup"] = status["last_backup"]
                result["status_conversations"] = status["conversations"]
                result["status_messages"] = status["messages"]
                result["computer_present"] = !(status["computer"] as? String ?? "").isEmpty
            } else { throw HouseholdError("Unknown WeChat check mode.") }
            result["status"] = "passed"
        } catch {
            result["status"] = "failed"
            result["error"] = error.localizedDescription
        }
        result["finished_at"] = ISO8601DateFormatter().string(from: Date())
        save()
    }
}
#endif
