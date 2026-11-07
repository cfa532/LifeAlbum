import CryptoKit
import ImageIO
import QuickLook
import SwiftUI

/// Every backed-up conversation of one chat app, most recent first.
struct ChatListView:View {
    let app:ChatApp
    @EnvironmentObject private var model:AppModel
    var body:some View {
        let scope=ChatPageCache.scope(model.identity,generation:model.contentGeneration)
        let cache=ChatPageCache.shared
        ChatListPage(app:app,cacheScope:scope,cacheEpoch:cache.epoch,
                     initial:cache.peek(CachedChatList.self,scope:scope,name:"list:"+app.rawValue))
            .id(scope+":\(cache.epoch):"+app.rawValue)
    }
}

private struct ChatListPage: View {
    let app: ChatApp
    @EnvironmentObject private var model: AppModel
    @State private var chats: [ChatSummary] = []
    @State private var keys: [String: SymmetricKey] = [:]
    @State private var locked: [ChatArchive: ChatCrypto.KeyFile] = [:]
    @State private var unlocking: ChatArchive?
    @State private var loaded = false
    @State private var failure: String?
    @State private var query = ""
    @State private var reload = 0
    @State private var discoveredArchives: [ChatArchive]?
    @State private var discovering = true
    @State private var discoveryFailure: String?
    @State private var discoveryRequest = UUID()
    let cacheScope:String
    let cacheEpoch:UInt64
    @State private var cachedList:CachedChatList?
    @State private var restored:Bool
    @State private var opened:String?
    @State private var pendingDelete:ChatSummary?
    @State private var deleting=false

    init(app:ChatApp,cacheScope:String,cacheEpoch:UInt64,initial:CachedChatList?) {
        self.app=app;self.cacheScope=cacheScope;self.cacheEpoch=cacheEpoch
        _cachedList=State(initialValue:initial);_restored=State(initialValue:initial != nil)
        let display=initial?.display ?? CachedChatDisplay()
        _chats=State(initialValue:display.chats)
        _keys=State(initialValue:display.keys)
        _locked=State(initialValue:display.locked)
        _loaded=State(initialValue:initial != nil)
        _discoveredArchives=State(initialValue:initial?.archives)
    }

    private func apply(_ snapshot:CachedChatList) {
        cachedList=snapshot
        chats=snapshot.display.chats;keys=snapshot.display.keys;locked=snapshot.display.locked
        discoveredArchives=snapshot.archives;loaded=true
    }


    private var cachedArchives: [ChatArchive] { ChatArchives.archives(for: app, in: model.backupObjects) }
    private var archives: [ChatArchive] { discoveredArchives ?? cachedArchives }
    private var discoveryKey: String {
        (model.identity?.cacheIdentity ?? "unpaired") + ".g\(model.contentGeneration):" +
        cachedArchives.map { $0.path + ":" + $0.index.contentID }.joined(separator: "|")
    }
    /// Reload when an archive is added, removed or replaced.
    private var loadKey: String {
        discoveryKey + "#" + archives.map { $0.path + ":" + $0.index.contentID + ":" + $0.keyFile.contentID }.joined(separator: "|") + "#\(reload)"
    }

    private var shown: [ChatSummary] {
        let sorted = chats.filter{ChatDeletions.allows($0.archive.path,$0.id,$0.lastTime)}.sorted { ($0.lastTime ?? .distantPast) > ($1.lastTime ?? .distantPast) }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(term) || $0.lastPreview.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        ChatListTable(rows: shown.filter { keys[$0.archive.path] != nil },
                      cachedAvatars: cachedList?.rowAvatars ?? [:],
                      resetToken: query,
                      onSelect: { opened = $0.uniqueID },
                      onRefresh: { await discover(); reload += 1 },
                      onDelete: app == .wechat ? {if !deleting {pendingDelete=$0}} : nil)
        .ignoresSafeArea(.container, edges: .bottom)
        .safeAreaInset(edge: .top, spacing: 0) {
            if discoveryFailure != nil || failure != nil || !locked.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if let discoveryFailure { Text(discoveryFailure).foregroundStyle(.red) }
                    if let failure { Text(failure).foregroundStyle(.red) }
                    ForEach(locked.keys.sorted { $0.path < $1.path }) { archive in
                        Button { unlocking = archive } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L("Enter the chat backup password"))
                                    Text(archiveLabel(archive)).font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "lock.fill") }
                        }
                    }
                    if !locked.isEmpty {
                        Text(L("Chats are encrypted on the computer with the password you chose there. This phone keeps the key in secure storage."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(uiColor: .secondarySystemBackground))
            }
        }
        .navigationDestination(item: $opened) { id in
            if let chat = chats.first(where: { $0.uniqueID == id }), let key = keys[chat.archive.path] {
                ChatView(chat: chat, key: key)
            }
        }
        .overlay {
            if loaded && !discovering && archives.isEmpty && failure == nil && discoveryFailure == nil {
                ContentUnavailableView {
                    Label(L("No {0} chats backed up", app.name), systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text(L("Chats are backed up from a computer where {0} is installed. They appear here after the first backup.", app.name))
                }
            } else if loaded && !query.isEmpty && shown.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if (!loaded || discovering) && chats.isEmpty && locked.isEmpty {
                ProgressView()
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Search chats"))
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ChatAttachmentsView(archives: archives.filter { keys[$0.path] != nil }, keys: keys)
                } label: { Image(systemName: "paperclip") }
                .accessibilityLabel(L("Attachments"))
                .disabled(keys.isEmpty)
            }
        }
        .nodeOfflineBar()
        .alert(L("Delete backed-up chat?"),isPresented:Binding(get:{pendingDelete != nil},set:{if !$0 && !deleting {pendingDelete=nil}}),presenting:pendingDelete){chat in
            Button(L("Delete"),role:.destructive){Task{await deleteChat(chat)}}.disabled(deleting)
            Button(L("Cancel"),role:.cancel){pendingDelete=nil}.disabled(deleting)
        }message:{chat in Text(L("Delete the existing backup of “{0}”? It will be removed from all devices of this LePan account. Future backups will include only new messages. The original chat in WeChat is unchanged.",chat.name))}
        .task {
            if !restored {
                if let snapshot=await ChatPageCache.shared.load(CachedChatList.self,scope:cacheScope,name:"list:"+app.rawValue) {apply(snapshot)}
                guard !Task.isCancelled else{return};restored=true
            }
        }
        .task(id: discoveryKey+":\(restored)") { if restored {await discover()} }
        .task(id: loadKey+":\(restored)") { if restored {await load()} }
        .sheet(item: $unlocking) { archive in
            if let file = locked[archive] {
                ChatPasswordSheet(label: archiveLabel(archive), file: file) { key in
                    ChatKeyStore.save(key, salt: file.salt)
                    unlocking = nil
                    reload += 1
                }
            }
        }
    }

    private func archiveLabel(_ archive: ChatArchive) -> String {
        let parts = archive.path.split(separator: "/")
        return parts.first.map(String.init) ?? archive.path
    }

    private func deleteChat(_ chat:ChatSummary) async {
        guard !deleting,let client=model.client(for:chat.archive.index),let identity=model.identity?.cacheIdentity else{return}
        deleting=true;defer{deleting=false;pendingDelete=nil}
        do {
            try await ChatDeletions.delete(chat,client:client)
            guard identity==model.identity?.cacheIdentity else{return}
            chats.removeAll{$0.uniqueID==chat.uniqueID};reload += 1
        }catch{failure=error.localizedDescription}
    }

    private func discover() async {
        guard let identity = model.identity else { return }
        let scope = discoveryKey
        let request = UUID()
        discoveryRequest = request
        discovering = true
        defer { if scope == discoveryKey && request == discoveryRequest { discovering = false } }
        do {
            let objects = try await DriveClient(identity: identity, backups: true).chatArchiveObjects(app: app.rawValue)
            try Task.checkCancellation()
            guard scope == discoveryKey, request == discoveryRequest else { return }
            discoveredArchives = ChatArchives.archives(for: app, in: objects)
            discoveryFailure = nil
        } catch is CancellationError { }
        catch { if scope == discoveryKey && request == discoveryRequest { discoveryFailure = error.localizedDescription } }
    }

    private func load() async {
        guard let identity=model.identity else{return}
        failure=nil
        if chats.isEmpty && locked.isEmpty {loaded=false}
        var accounts:[CachedChatAccount]=[],blocked:[CachedLockedChat]=[]
        for archive in archives {
            guard let client=model.client(for:archive.index) else{continue}
            do {
                let file=try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile,with:client))
                guard let key=await Task.detached(priority:.userInitiated,operation:{ChatKeyStore.load(salt:file.salt)}).value else {
                    blocked.append(CachedLockedChat(archive:archive,keyFile:file));continue
                }
                let data=try await ChatArchives.open(archive.index,name:"index.json",key:key,with:client)
                let rows=try await ChatArchives.loadSummaries(from:data,archive:archive,key:key,client:client)
                accounts.append(CachedChatAccount(archive:archive,keyFile:file,key:key,chats:rows))
            }catch {
                guard !Task.isCancelled else{return}
                failure=error.localizedDescription
                // A failed refresh must not erase a previously usable account.
                if let saved=cachedList?.accounts.first(where:{$0.archive.path==archive.path}),cachedList?.display.keys[archive.path] != nil {accounts.append(saved)}
                else if let saved=cachedList?.locked.first(where:{$0.archive.path==archive.path}) {blocked.append(saved)}
            }
        }
        guard !Task.isCancelled,model.identity?.cacheIdentity==identity.cacheIdentity,
              cacheScope==ChatPageCache.scope(model.identity,generation:model.contentGeneration),cacheEpoch==ChatPageCache.shared.epoch else{return}
        let sourceArchives=archives
        let snapshot=await Task.detached(priority:.userInitiated){[accounts,blocked] in
            CachedChatList(archives:sourceArchives,accounts:accounts,locked:blocked).preparedAvatars()
        }.value
        guard !Task.isCancelled,cacheEpoch==ChatPageCache.shared.epoch else{return}
        // Applying it must not replace a freshly discovered archive list.
        let discovered=discoveredArchives
        apply(snapshot);discoveredArchives=discovered
        ChatPageCache.shared.save(snapshot,scope:cacheScope,name:"list:"+app.rawValue,epoch:cacheEpoch)
    }

}

private struct ChatPasswordSheet: View {
    let label: String
    let file: ChatCrypto.KeyFile
    let unlocked: (SymmetricKey) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var checking = false
    @State private var wrong = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(L("Password"), text: $password)
                        .textContentType(.password)
                        .onSubmit(check)
                } footer: {
                    Text(wrong ? L("That password is incorrect. Passwords are case-sensitive.") : label)
                        .foregroundStyle(wrong ? .red : .secondary)
                }
                if checking { ProgressView() }
            }
            .navigationTitle(L("Chat backup password"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Unlock"), action: check).disabled(password.isEmpty || checking)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func check() {
        guard !password.isEmpty, !checking else { return }
        checking = true
        wrong = false
        let password = password, file = file
        Task {
            // 600,000 PBKDF2 rounds: keep them off the main thread.
            let key = await Task.detached { ChatCrypto.key(password: password, for: file) }.value
            checking = false
            if let key { unlocked(key) } else { wrong = true }
        }
    }
}

/// One conversation, opened at its newest month; earlier months load on demand.
struct ChatView:View {
    let chat:ChatSummary
    let key:SymmetricKey
    @EnvironmentObject private var model:AppModel
    var body:some View {
        let scope=ChatPageCache.scope(model.identity,generation:model.contentGeneration)
        let name="messages:"+chat.archive.path+":"+chat.id+":"+ChatPageCache.keyTag(key)
        let cache=ChatPageCache.shared
        ChatMessagePage(chat:chat,key:key,cacheScope:scope,cacheName:name,cacheEpoch:cache.epoch,
                        initial:cache.peek(CachedChatMessages.self,scope:scope,name:name))
            .id(scope+":"+name+":\(cache.epoch)")
    }
}

private struct ChatMessagePage: View {
    let chat: ChatSummary
    let key: SymmetricKey
    @EnvironmentObject private var model: AppModel
    @State private var messages: [ChatMessage] = []
    @State private var loadedMonthNames:[String] = []
    @State private var loading = false
    @State private var refreshTask:Task<Void,Never>?
    @State private var earlierTask:Task<Void,Never>?
    @State private var failure: String?
    @State private var avatarSource: ChatSummary?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    let cacheScope:String
    let cacheName:String
    let cacheEpoch:UInt64
    @State private var restored:Bool
    @State private var scrollPosition:Int?
    @State private var pullingNewer=false
    @State private var pageVisible=false

    init(chat:ChatSummary,key:SymmetricKey,cacheScope:String,cacheName:String,cacheEpoch:UInt64,initial:CachedChatMessages?) {
        self.chat=chat;self.key=key;self.cacheScope=cacheScope;self.cacheName=cacheName;self.cacheEpoch=cacheEpoch
        _messages=State(initialValue:(initial?.messages ?? []).filter{ChatDeletions.allows(chat.archive.path,chat.id,$0.time)})
        _loadedMonthNames=State(initialValue:initial?.months ?? [])
        _scrollPosition=State(initialValue:initial?.position)
        _restored=State(initialValue:initial != nil)
    }
    private func remember() {
        ChatPageCache.shared.save(CachedChatMessages(messages:messages,months:loadedMonthNames,position:scrollPosition),
                                  scope:cacheScope,name:cacheName,epoch:cacheEpoch)
    }


    private var currentChat: ChatSummary { avatarSource ?? chat }
    private var earlierMonth:String? {
        let oldest=loadedMonthNames.min()
        return currentChat.months.first {month in
            !loadedMonthNames.contains(month) && (oldest.map{month < $0} ?? true)
        }
    }
    private var hasEarlier:Bool {earlierMonth != nil}

    private var canvas: Color { colorScheme == .dark ? Color(white: 0.07) : Color(white: 0.93) }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        if hasEarlier {
                            Button(L("Load earlier messages")) { Task { await loadMonth() } }
                                .disabled(loading)
                                .padding(.vertical, 8)
                        }
                        if let failure { Text(failure).foregroundStyle(.red).padding() }
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            if let time = message.time, ChatDates.needsTimestamp(time, after: index == 0 ? nil : messages[index - 1].time) {
                                Text(ChatDates.separator(time))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                            }
                            ChatBubble(message: message, showSender: chat.isRoom, avatar: (avatarSource ?? chat).avatar(for: message),
                                       fallbackName: message.sender.isEmpty ? chat.name : message.sender,
                                       maxWidth: min(560, max(100, geometry.size.width - 112)),chat:chat,key:key)
                                .id(message.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .background(ChatPullUpObserver(enabled:pageVisible){scroll in
                        guard !pullingNewer else{return}
                        pullingNewer=true
                        Task {
                            await refreshChat()
                            if pageVisible,ChatPullUpObserver.atBottom(scroll),let last=messages.last {proxy.scrollTo(last.id,anchor:.bottom)}
                            pullingNewer=false
                        }
                    })
                }
                .scrollBounceBehavior(.always)
                .scrollPosition(id:$scrollPosition,anchor:.top)
                .overlay { if loading && messages.isEmpty { ProgressView() } }
                .overlay(alignment:.bottom){if pullingNewer{ProgressView().padding(12)}}
                .task {
                    if !restored {
                        if let saved=await ChatPageCache.shared.load(CachedChatMessages.self,scope:cacheScope,name:cacheName) {
                            messages=saved.messages.filter{ChatDeletions.allows(chat.archive.path,chat.id,$0.time)};loadedMonthNames=saved.months;scrollPosition=saved.position
                        }
                        guard !Task.isCancelled else{return};restored=true
                    }
                    if let position=scrollPosition {proxy.scrollTo(position,anchor:.top)}
                    else if let last=messages.last {proxy.scrollTo(last.id,anchor:.bottom)}
                    if loadedMonthNames.isEmpty {
                        await refreshChat()
                        if let last=messages.last {proxy.scrollTo(last.id,anchor:.bottom)}
                    }
                }
                .refreshable {
                    await loadMonth(waitForRefresh:true)
                }
            }
        }
        .background(canvas)
        .navigationTitle(chat.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {pageVisible=true}
        .onDisappear {pageVisible=false;refreshTask?.cancel();earlierTask?.cancel();if restored {remember()}}
        .onChange(of:scenePhase){_,phase in if phase != .active,restored {remember()}}
        .task(id: "\(scenePhase):\(restored)") {
            guard scenePhase == .active,restored else { return }
            while !Task.isCancelled {
                await refreshChat()
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    NavigationLink(L("Attachments")) { ChatAttachmentsView(archives:[chat.archive],keys:[chat.archive.path:key],conversationID:chat.id) }
                    Button { UIPasteboard.general.string = chat.name } label: { Label(L("Copy"), systemImage: "doc.on.doc") }
                    Button(L("Load earlier messages")) { Task { await loadMonth() } }
                        .disabled(loading || !hasEarlier)
                } label: { Image(systemName: "ellipsis").foregroundStyle(.primary) }
                .accessibilityLabel(L("More actions for {0}", chat.name))
            }
        }
    }

    /// Revalidate both the month list and avatars before fetching newer messages.
    private func refreshIndex() async throws {
        guard let identity = model.identity else { return }
        let client = DriveClient(identity: identity, backups: true)
        _ = try await ChatDeletions.read(chat.archive.path,client:client)
        messages=messages.filter{ChatDeletions.allows(chat.archive.path,chat.id,$0.time)}
        guard let index = try await client.backupObject(at: chat.archive.path + "/index.json.enc") else {throw HouseholdError(L("This file is not in the backup yet."))}
        guard index.contentID.isEmpty || index.contentID != (avatarSource ?? chat).archive.index.contentID else { return }
        let archive = ChatArchive(path: chat.archive.path, keyFile: chat.archive.keyFile, index: index)
        let data = try await ChatArchives.open(index,name:"index.json",key:key,with:client)
        let id = chat.id
        let updated = try await ChatArchives.loadSummaries(from:data,archive:archive,key:key,client:client).first { $0.id==id }
        try Task.checkCancellation()
        avatarSource = updated
    }

    private func refreshChat() async {
        // Pull-to-refresh waits for an earlier-month read instead of silently
        // returning while it is busy. Simultaneous refreshes share one operation.
        if let refreshTask {await refreshTask.value;return}
        let pendingEarlier=earlierTask
        let task=Task {
            if let pendingEarlier {await pendingEarlier.value}
            guard !Task.isCancelled else{return}
            await refreshContents()
        }
        refreshTask=task
        await task.value
        refreshTask=nil
    }

    private func refreshContents() async {
        guard !loading, let identity=model.identity, !currentChat.months.isEmpty else{return}
        let generation=model.contentGeneration
        loading=true
        defer{loading=false}
        do {
            try await refreshIndex()
            let client=DriveClient(identity:identity,backups:true)
            // Keep the oldest loaded month even when a new month appears.
            let oldest=loadedMonthNames.min() ?? currentChat.months.first ?? ""
            let months=currentChat.months.filter{$0 >= oldest}
            var refreshed:[ChatMessage]=[]
            for month in months {
                let name=ChatArchives.monthName(currentChat,month:month)
                guard let object=try await client.backupObject(at:chat.archive.path+"/"+name+".enc") else{throw HouseholdError(L("This file is not in the backup yet."))}
                let data=try await ChatArchives.open(object,name:name,key:key,with:client)
                let base=(Int(month.replacingOccurrences(of:"-",with:"")) ?? 0)*1_000_000
                let rows=try await Task.detached(priority:.userInitiated){try ChatArchives.messages(from:data,startingAt:base)}.value
                refreshed=rows.filter{ChatDeletions.allows(chat.archive.path,chat.id,$0.time)}+refreshed
            }
            try Task.checkCancellation()
            guard model.identity?.cacheIdentity==identity.cacheIdentity,model.contentGeneration==generation else{return}
            messages=refreshed;loadedMonthNames=months;failure=nil;remember()
        } catch is CancellationError {} catch {failure=error.localizedDescription}
    }

    private func loadMonth(waitForRefresh:Bool=false) async {
        if let earlierTask {await earlierTask.value;return}
        let pendingRefresh=refreshTask
        guard waitForRefresh || pendingRefresh==nil else{return}
        let task=Task{
            if let pendingRefresh {await pendingRefresh.value}
            guard !Task.isCancelled else{return}
            await loadEarlierMonth()
        }
        earlierTask=task
        await task.value
        earlierTask=nil
    }

    private func loadEarlierMonth() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        failure = nil
        do {
            guard let identity = model.identity else { return }
            let generation=model.contentGeneration
            try await refreshIndex()
            guard let month=earlierMonth else{return}
            let name=ChatArchives.monthName(currentChat,month:month)
            let path=chat.archive.path+"/"+name+".enc"
            let client = DriveClient(identity: identity, backups: true)
            guard let object = try await client.backupObject(at: path) else {
                throw HouseholdError(L("This month of the chat is not in the backup listing. Pull to refresh Synced devices."))
            }
            let data = try await ChatArchives.open(object,name:name,key:key,with:client)
            // Earlier months go above; ids stay unique and ascending.
            let base = (Int(month.replacingOccurrences(of:"-",with:"")) ?? 0)*1_000_000
            let earlier = try await Task.detached(priority: .userInitiated) {
                try ChatArchives.messages(from: data, startingAt: base)
            }.value
            try Task.checkCancellation()
            guard model.identity?.cacheIdentity==identity.cacheIdentity,model.contentGeneration==generation else{return}
            // Keep the message the reader was at in place; the earlier month
            // sits above it to scroll up into (as on Android). Prepending at
            // the top of the scroll view otherwise showed the new month's start.
            let reading = messages.first?.id
            messages = earlier.filter{ChatDeletions.allows(chat.archive.path,chat.id,$0.time)} + messages
            if let reading { scrollPosition = reading }
            loadedMonthNames.append(month)
            remember()
        } catch is CancellationError {} catch {
            failure = error.localizedDescription
        }
    }
}


private struct ChatBubble: View {
    let message: ChatMessage
    let showSender: Bool
    let avatar: Data?
    let fallbackName: String
    let maxWidth: CGFloat
    let chat: ChatSummary
    let key: SymmetricKey
    @Environment(\.colorScheme) private var colorScheme

    private var fill: Color {
        if message.fromMe { return colorScheme == .dark ? Color(red: 0.24, green: 0.69, blue: 0.35) : Color(red: 0.58, green: 0.93, blue: 0.41) }
        return colorScheme == .dark ? Color(white: 0.17) : .white
    }

    var body: some View {
        if message.type == 10000 {
            Text(message.text).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.horizontal, 40)
        } else {
            HStack(alignment: .top, spacing: 10) {
                if message.fromMe { Spacer(minLength: 0) }
                if !message.fromMe { ChatAvatar(data: avatar, name: fallbackName, fromMe: false) }
                VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 5) {
                    if showSender && !message.fromMe && !message.sender.isEmpty {
                        Text(message.sender).font(.caption).foregroundStyle(.secondary)
                    }
                    Group {
                        if let attachment=message.attachment {
                            ChatAttachmentBubble(attachment:attachment,archive:chat.archive,key:key)
                        } else {
                            VStack(alignment:.leading,spacing:4) {
                                Text(message.bubbleText(inGroup:showSender)).textSelection(.enabled)
                                if [3,34,43,47].contains(message.type) || (message.type==49 && message.subType==6) {
                                    Text(L("Attachment unavailable for this message")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                        .font(.body).foregroundStyle(message.fromMe ? Color.black : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, message.attachment == nil ? 12 : 0)
                        .padding(.vertical, message.attachment == nil ? 10 : 0)
                        .background(message.attachment == nil ? fill : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(alignment: message.fromMe ? .topTrailing : .topLeading) {
                            if message.attachment == nil {
                                ChatBubbleTail(outgoing: message.fromMe).fill(fill).frame(width: 6, height: 12)
                                    .offset(x: message.fromMe ? 6 : -6, y: 14)
                            }
                        }
                }
                .frame(maxWidth: maxWidth, alignment: message.fromMe ? .trailing : .leading)
                if message.fromMe { ChatAvatar(data: avatar, name: "", fromMe: true) }
                if !message.fromMe { Spacer(minLength: 0) }
            }
        }
    }
}


private struct ChatAttachmentsView:View {
    let archives:[ChatArchive]
    let keys:[String:SymmetricKey]
    var conversationID:String?=nil
    @EnvironmentObject private var model:AppModel
    var body:some View {
        let scope=ChatPageCache.scope(model.identity,generation:model.contentGeneration)
        let name="gallery:"+archives.map{$0.path+":"+(keys[$0.path].map(ChatPageCache.keyTag) ?? "locked")}.sorted().joined(separator:"|")
        let cache=ChatPageCache.shared
        ChatAttachmentsPage(archives:archives,keys:keys,conversationID:conversationID,cacheScope:scope,cacheName:name,cacheEpoch:cache.epoch,
                            initial:cache.peek(CachedChatGallery.self,scope:scope,name:name))
            .id(scope+":"+name+":"+(conversationID ?? "all")+":\(cache.epoch)")
    }
}

private struct ChatAttachmentsPage: View {
    let archives: [ChatArchive]
    let keys: [String:SymmetricKey]
    var conversationID: String? = nil
    @EnvironmentObject private var model: AppModel
    @State private var items: [ChatGalleryItem] = []
    @State private var loading=true
    @State private var failure: String?
    @State private var query=""
    @State private var selected: ChatGalleryItem?
    let cacheScope:String
    let cacheName:String
    let cacheEpoch:UInt64
    @State private var cachedGallery:CachedChatGallery?
    @State private var restored:Bool

    init(archives:[ChatArchive],keys:[String:SymmetricKey],conversationID:String?,cacheScope:String,cacheName:String,cacheEpoch:UInt64,initial:CachedChatGallery?) {
        self.archives=archives;self.keys=keys;self.conversationID=conversationID
        self.cacheScope=cacheScope;self.cacheName=cacheName;self.cacheEpoch=cacheEpoch
        _items=State(initialValue:initial?.items ?? []);_loading=State(initialValue:initial==nil)
        _cachedGallery=State(initialValue:initial);_restored=State(initialValue:initial != nil)
    }

    private var shown:[ChatGalleryItem] {
        items.filter { item in
            ChatDeletions.allows(item.attachment,archive:item.archive.path,conversation:conversationID) &&
            (conversationID==nil || item.attachment.conversation_id==conversationID || item.attachment.conversation_ids?.contains(conversationID ?? "")==true) &&
            (query.isEmpty || item.attachment.userName.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        List {
            if let failure { Text(failure).foregroundStyle(.red) }
            ForEach(shown) { item in
                Button { selected=item } label: {
                    HStack(spacing:12) {
                        Image(systemName:item.attachment.kind=="image" ? "photo" : item.attachment.kind=="video" ? "video" : item.attachment.kind=="audio" ? "waveform" : "doc")
                            .font(.title2).frame(width:32)
                        VStack(alignment:.leading,spacing:3) {
                            Text(item.attachment.userName).foregroundStyle(.primary).lineLimit(2)
                            Text(item.attachment.userDetails).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .overlay {
            if loading && items.isEmpty { ProgressView() }
            else if !loading && shown.isEmpty && failure==nil { ContentUnavailableView(L("No attachments in this backup yet"),systemImage:"paperclip") }
        }
        .navigationTitle(L("Attachments")).navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,prompt:L("Search"))
        .task {
            if !restored {
                if let saved=await ChatPageCache.shared.load(CachedChatGallery.self,scope:cacheScope,name:cacheName) {cachedGallery=saved;items=saved.items;loading=false}
                guard !Task.isCancelled else{return};restored=true
            }
            await load()
        }.refreshable { if restored {await load()} }
        .sheet(item:$selected) { item in if let key=keys[item.archive.path] { ChatAttachmentViewer(attachment:item.attachment,archive:item.archive,key:key) } }
    }
    private func load() async {
        guard let identity=model.identity else{return}
        loading=true;defer{loading=false};failure=nil
        var found:[CachedGalleryAccount]=[]
        for archive in archives {
            guard let key=keys[archive.path] else{continue}
            do {
                let client=DriveClient(identity:identity,backups:true)
                guard let object=try await client.backupObject(at:archive.path+"/attachments.json.enc") else {
                    if let previous=cachedGallery?.accounts.first(where:{$0.archive.path==archive.path}) {found.append(previous)}
                    continue
                }
                let data=try await ChatArchives.open(object,name:"attachments.json",key:key,with:client)
                _ = try await ChatDeletions.read(archive.path,client:client)
                let catalog=try await Task.detached(priority:.userInitiated){ try JSONDecoder().decode(ChatAttachmentCatalog.self,from:data) }.value
                guard catalog.version==1 else{throw HouseholdError(L("Unsupported backup format"))}
                found.append(CachedGalleryAccount(archive:archive,attachments:catalog.attachments.filter{$0.kind != "preview"}))
            } catch is CancellationError{return}
            catch {
                failure=error.localizedDescription
                if let previous=cachedGallery?.accounts.first(where:{$0.archive.path==archive.path}) {found.append(previous)}
            }
        }
        guard !Task.isCancelled,model.identity?.cacheIdentity==identity.cacheIdentity,
              cacheScope==ChatPageCache.scope(model.identity,generation:model.contentGeneration),cacheEpoch==ChatPageCache.shared.epoch else{return}
        let snapshot=await Task.detached(priority:.userInitiated){CachedChatGallery(accounts:found)}.value
        guard !Task.isCancelled,cacheEpoch==ChatPageCache.shared.epoch else{return}
        cachedGallery=snapshot;items=snapshot.items
        ChatPageCache.shared.save(snapshot,scope:cacheScope,name:cacheName,epoch:cacheEpoch)
    }
}

private struct ChatAttachmentBubble: View {
    let attachment: ChatAttachment
    let archive: ChatArchive
    let key: SymmetricKey
    @EnvironmentObject private var model: AppModel
    @State private var image: UIImage?
    @State private var loading=false
    @State private var failure=false
    @State private var show=false
    var body: some View {
        Button { show=true } label: {
            // Photos take a fixed box before they decode: the catalog has no
            // dimensions, and a bubble that grew on load pushed the rows around.
            if (attachment.preview ?? attachment).isImage {
                Color(.secondarySystemFill).frame(width:180,height:180)
                    .overlay {
                        if let image { Image(uiImage:image).resizable().scaledToFill() }
                        else if loading { ProgressView() }
                        else { Image(systemName:failure ? "arrow.clockwise" : "photo").font(.title2).foregroundStyle(.secondary) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius:3))
            }
            else {
                HStack(spacing:10) {
                    if loading { ProgressView() }
                    else { Image(systemName:attachment.kind=="image" ? "photo" : attachment.kind=="video" ? "play.rectangle" : attachment.kind=="audio" ? "waveform" : "doc").font(.title2) }
                    VStack(alignment:.leading,spacing:3) {
                        Text(attachment.userName).lineLimit(2)
                        Text(failure ? L("Retry") : attachment.userDetails).font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth:220,alignment:.leading)
            }
        }
        .buttonStyle(.plain).accessibilityLabel(attachment.userName)
        .task(id:attachment.sha256+":"+(attachment.preview?.sha256 ?? "")) {
            let displayed=attachment.preview ?? attachment
            guard displayed.isImage,let identity=model.identity else{return}
            loading=true;defer{loading=false}
            do {
                let client=DriveClient(identity:identity,backups:true)
                let file=try await ChatAttachmentFiles.shared.file(displayed,archive:archive,key:key,client:client)
                let decoded=await Task.detached(priority:.utility){try? Data(contentsOf:file)}.value
                let preview=await Task.detached(priority:.utility){decoded.flatMap{ThumbnailStore.imagePreview(in:$0)}}.value
                guard !Task.isCancelled,identity.cacheIdentity==model.identity?.cacheIdentity else{return}
                image=preview
            } catch is CancellationError {} catch {failure=true}
        }
        .sheet(isPresented:$show){ChatAttachmentViewer(attachment:attachment,archive:archive,key:key)}
    }
}

private struct ChatAttachmentViewer: View {
    let attachment: ChatAttachment
    let archive: ChatArchive
    let key: SymmetricKey
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var url:URL?
    @State private var failure:String?
    @State private var reload=0
    @State private var received:Int64=0
    @State private var sharing=false
    @State private var lease:MediaCacheLease?
    private var shown:ChatAttachment {attachment.userFile ?? attachment}
    var body: some View {
        NavigationStack {
            Group {
                if let url {
                    if shown.format != "wechat-dat",QLPreviewController.canPreview(url as NSURL) {
                        ChatAttachmentQuickLook(url:url).id(url)
                    } else {
                        VStack(spacing:16){
                            Image(systemName:"doc").font(.largeTitle)
                            Text(shown.displayName).multilineTextAlignment(.center)
                            Text(shown.contentType.localizedDescription ?? shown.fileExtension.uppercased()).font(.caption).foregroundStyle(.secondary)
                            Text(L("This file type does not have a preview.")).foregroundStyle(.secondary)
                            Button(L("Open in another app")){sharing=true}
                        }.padding()
                    }
                }
                else if let failure {
                    VStack(spacing:16){Text(failure);Button(L("Retry")){reload+=1}}.padding()
                } else {
                    VStack(spacing:12){
                        ProgressView(value:Double(received),total:Double(max(1,shown.size)))
                        Text(L("Downloading…"))
                        Text(ByteCountFormatter.string(fromByteCount:received,countStyle:.file)+" / "+ByteCountFormatter.string(fromByteCount:shown.size,countStyle:.file)).font(.caption).foregroundStyle(.secondary)
                    }.padding(32)
                }
            }
            .navigationTitle(attachment.userName).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction){Button(L("Close")){dismiss()}}
                ToolbarItemGroup(placement:.topBarTrailing){
                    if url != nil {Button{sharing=true}label:{Image(systemName:"square.and.arrow.up")}.accessibilityLabel(L("Share"))}
                }
            }
            .sheet(isPresented:$sharing){if let url{ChatAttachmentShareSheet(url:url,name:shown.fileName,type:shown.contentType.identifier)}}
            .task(id:shown.id+":"+shown.sha256+":"+shown.fileName+":\(reload)") {
                guard let identity=model.identity else{return}
                url=nil;failure=nil;received=0;lease=nil
                guard attachment.userFile != nil else{failure=L("Attachment unavailable for this message");return}
                do {
                    let client=DriveClient(identity:identity,backups:true)
                    let file=try await ChatAttachmentFiles.shared.file(shown,archive:archive,key:key,client:client,progress:{ done,_ in Task{@MainActor in received=done} })
                    guard !Task.isCancelled,identity.cacheIdentity==model.identity?.cacheIdentity else{return}
                    lease=await ChatAttachmentFiles.shared.leaseForFile(file)
                    url=file
                } catch is CancellationError {if !Task.isCancelled{failure=L("Loading was interrupted. Try again.")}} catch {failure=error.localizedDescription}
            }
        }
    }
}

private struct ChatAttachmentShareSheet:UIViewControllerRepresentable {
    let url:URL
    let name:String
    let type:String
    func makeUIViewController(context:Context)->UIActivityViewController {
        UIActivityViewController(activityItems:[Item(url:url,name:name,type:type)],applicationActivities:nil)
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context){}
    final class Item:NSObject,UIActivityItemSource {
        let url:URL;let name:String;let type:String
        init(url:URL,name:String,type:String){self.url=url;self.name=name;self.type=type}
        func activityViewControllerPlaceholderItem(_ controller:UIActivityViewController)->Any{url}
        func activityViewController(_ controller:UIActivityViewController,itemForActivityType activityType:UIActivity.ActivityType?)->Any?{url}
        func activityViewController(_ controller:UIActivityViewController,dataTypeIdentifierForActivityType activityType:UIActivity.ActivityType?)->String{type}
        func activityViewController(_ controller:UIActivityViewController,subjectForActivityType activityType:UIActivity.ActivityType?)->String{name}
    }
}

private struct ChatAttachmentQuickLook:UIViewControllerRepresentable {
    let url:URL
    func makeCoordinator()->Coordinator{Coordinator(url)}
    func makeUIViewController(context:Context)->QLPreviewController{let view=QLPreviewController();view.dataSource=context.coordinator;return view}
    func updateUIViewController(_ controller:QLPreviewController,context:Context){
        guard context.coordinator.url != url else{return}
        context.coordinator.url=url;controller.reloadData()
    }
    final class Coordinator:NSObject,QLPreviewControllerDataSource {
        var url:URL
        init(_ url:URL){self.url=url}
        func numberOfPreviewItems(in controller:QLPreviewController)->Int{1}
        func previewController(_ controller:QLPreviewController,previewItemAt index:Int)->QLPreviewItem{url as NSURL}
    }
}

private struct ChatBubbleTail: SwiftUI.Shape {
    let outgoing: Bool
    func path(in rect: CGRect) -> Path {
        Path { path in
            let edge = outgoing ? rect.minX : rect.maxX
            path.move(to: CGPoint(x: edge, y: rect.minY))
            path.addLine(to: CGPoint(x: outgoing ? rect.maxX : rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: edge, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

private struct ChatAvatar: View {
    let data: Data?
    let name: String
    let fromMe: Bool
    @State private var image: UIImage?

    init(data: Data?, name: String, fromMe: Bool) {
        self.data = data; self.name = name; self.fromMe = fromMe
        _image = State(initialValue: data.flatMap(ChatAvatarImages.cached))
    }

    var body: some View {
        ZStack {
            Color(.systemGray4)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if fromMe || name.isEmpty { Image(systemName: "person.fill").foregroundStyle(.secondary) }
            else { Text(String(name.prefix(1))).font(.headline).foregroundStyle(.secondary) }
        }
        .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: data) {
            let data = data
            image = data.flatMap(ChatAvatarImages.cached)
            if image != nil { return }
            let decoded = await Task.detached(priority: .utility) { data.flatMap(ChatAvatarImages.image) }.value
            guard !Task.isCancelled else { return }
            image = decoded
        }
    }
}


enum ChatDates {
    /// Today: the time; this year: day and month; otherwise the full date.
    static func short(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    static func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

    static func needsTimestamp(_ time: Date, after previous: Date?) -> Bool {
        guard let previous else { return true }
        return !Calendar.current.isDate(time, inSameDayAs: previous) || abs(time.timeIntervalSince(previous)) >= 300
    }

    static func separator(_ time: Date) -> String {
        time.formatted(date: Calendar.current.isDateInToday(time) ? .omitted : .abbreviated, time: .shortened)
    }
}
