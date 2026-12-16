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
    @State private var searching=false
    @FocusState private var searchFocused:Bool
    @ObservedObject private var connection = NodeConnection.shared
    @Environment(\.scenePhase) private var scenePhase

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


    @State private var cachedArchivesStamp: String?
    @State private var cachedArchivesValue: [ChatArchive] = []
    /// The listing is only scanned when it actually changes; deriving this on
    /// every body evaluation walked the whole backup listing again and again.
    private var cachedArchives: [ChatArchive] {
        let objects = model.backupObjects
        let stamp = objects.isEmpty ? "empty" : "\(model.contentGeneration):\(objects.count):\(objects.first!.id):\(objects.last!.id)"
        if cachedArchivesStamp == stamp { return cachedArchivesValue }
        cachedArchivesStamp = stamp
        cachedArchivesValue = ChatArchives.archives(for: app, in: objects)
        return cachedArchivesValue
    }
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
            if searching {
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L("Search chats"), text: $query)
                            .focused($searchFocused).submitLabel(.search).autocorrectionDisabled()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    Button(L("Cancel")) { query = ""; searching = false }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color(uiColor: .systemBackground))
                .onAppear { searchFocused = true }
            }
        }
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
            if loaded && !discovering && archives.isEmpty && failure == nil && discoveryFailure == nil && !connection.offline {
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
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel(L("Search chats"))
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
        // A backup may have arrived while the app was away; a newer index reloads the list.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, restored { Task { await discover() } }
        }
        // A load that failed while Offline left no error; read again once the node answers.
        .onChange(of: connection.offline) { wasOffline, offline in
            guard wasOffline, !offline, restored else { return }
            Task { await discover() }
            reload += 1
        }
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
        }catch{failure=chatFailure(error)}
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
        catch { if scope == discoveryKey && request == discoveryRequest { discoveryFailure = chatFailure(error) } }
    }

    private func load() async {
        guard let identity=model.identity else{return}
        failure=nil
        if chats.isEmpty && locked.isEmpty {loaded=false}
        var accounts:[CachedChatAccount]=[],blocked:[CachedLockedChat]=[]
        var indexes:[String:Data]=[:]
        for archive in archives {
            guard let client=model.client(for:archive.index) else{continue}
            do {
                let file=try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile,with:client))
                guard let key=await Task.detached(priority:.userInitiated,operation:{ChatKeyStore.load(salt:file.salt)}).value else {
                    blocked.append(CachedLockedChat(archive:archive,keyFile:file));continue
                }
                let data=try await ChatArchives.open(archive.index,name:"index.json",key:key,with:client)
                let held=cachedList?.accounts.first{$0.archive.path==archive.path}?.avatars ?? [:]
                let rows=try await ChatArchives.loadSummaries(from:data,archive:archive,client:client,avatars:held)
                accounts.append(CachedChatAccount(archive:archive,keyFile:file,key:key,chats:rows))
                indexes[archive.path]=data
            }catch {
                guard !Task.isCancelled else{return}
                failure=chatFailure(error)
                // A failed refresh must not erase a previously usable account.
                if let saved=cachedList?.accounts.first(where:{$0.archive.path==archive.path}),cachedList?.display.keys[archive.path] != nil {accounts.append(saved)}
                else if let saved=cachedList?.locked.first(where:{$0.archive.path==archive.path}) {blocked.append(saved)}
            }
        }
        let sourceArchives=archives
        guard await show(accounts,blocked,archives:sourceArchives,identity:identity) else{return}
        // The chats are on screen; new avatars follow.
        for (position,account) in accounts.enumerated() {
            guard let data=indexes[account.archive.path],let key=account.key,let client=model.client(for:account.archive.index) else{continue}
            do {
                guard let images=try await ChatArchives.loadAvatars(from:data,archive:account.archive,key:key,client:client) else{continue}
                let updated=try await ChatArchives.background { () throws -> CachedChatAccount? in
                    guard images != account.avatars else{return nil}
                    let shown=Set(account.rows.map(\.id))
                    let rows=try ChatArchives.summaries(from:data,archive:account.archive,avatars:images).filter{shown.contains($0.id)}
                    return CachedChatAccount(archive:account.archive,keyFile:account.keyFile,key:key,chats:rows)
                }
                guard let updated else{continue}
                accounts[position]=updated
                guard await show(accounts,blocked,archives:sourceArchives,identity:identity) else{return}
            }catch {
                guard !Task.isCancelled else{return}
                failure=chatFailure(error)
            }
        }
    }

    /// Puts loaded accounts on screen and into the page cache. False when the
    /// page they were loaded for is gone.
    private func show(_ accounts:[CachedChatAccount],_ blocked:[CachedLockedChat],archives sourceArchives:[ChatArchive],identity:DeviceIdentity) async -> Bool {
        guard !Task.isCancelled,model.identity?.cacheIdentity==identity.cacheIdentity,
              cacheScope==ChatPageCache.scope(model.identity,generation:model.contentGeneration),cacheEpoch==ChatPageCache.shared.epoch else{return false}
        let snapshot=await Task.detached(priority:.userInitiated){[accounts,blocked] in
            CachedChatList(archives:sourceArchives,accounts:accounts,locked:blocked).preparedAvatars()
        }.value
        guard !Task.isCancelled,cacheEpoch==ChatPageCache.shared.epoch else{return false}
        // Applying it must not replace a freshly discovered archive list.
        let discovered=discoveredArchives
        apply(snapshot);discoveredArchives=discovered
        ChatPageCache.shared.save(snapshot,scope:cacheScope,name:"list:"+app.rawValue,epoch:cacheEpoch)
        return true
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
        let initial=cache.peek(CachedChatMessages.self,scope:scope,name:name)
        let opening=cache.peek(CachedChatMessages.self,scope:scope,name:name+":opening-v1") ?? initial?.openingWindow()
        ChatMessagePage(chat:chat,key:key,cacheScope:scope,cacheName:name,cacheEpoch:cache.epoch,
                        initial:initial,opening:opening)
            .id(scope+":"+name+":\(cache.epoch)")
    }
}

private struct ChatMessagePage: View {
    let chat: ChatSummary
    let key: SymmetricKey
    @EnvironmentObject private var model: AppModel
    @State private var messages: [ChatMessage] = []
    @State private var loadedMonthNames:[String] = []
    @State private var monthVersions:[String:String] = [:]
    @State private var monthPages:[String:[ChatMessage]] = [:]
    @State private var historyComplete=false
    @State private var appliedCutoff:Int64
    @State private var messageRevision:UInt64=0
    @State private var invalidatedHeightIDs:Set<Int>=[]
    @State private var loading = false
    @State private var refreshTask:Task<Void,Never>?
    @State private var earlierTask:Task<Void,Never>?
    @State private var failure: String?
    @State private var avatarSource: ChatSummary?
    /// An index whose avatar file is still to be read.
    @State private var avatarIndex: Data?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    let cacheScope:String
    let cacheName:String
    let cacheEpoch:UInt64
    let initial:CachedChatMessages?
    let opening:CachedChatMessages?
    @State private var restored:Bool
    @State private var readingPosition = ChatReadingPosition()
    @State private var pullingNewer=false
    @State private var pageVisible=false
    @State private var selectedAttachment: ChatAttachment?
    @State private var openNote: ChatMessage?
    @State private var refreshedCover: ChatCoverRefresh?
    @State private var searching = false
    @State private var jump: ChatJump?
    /// The newest message shown when the chat opened. Messages newer than it,
    /// loaded while opening, move the chat to its end once; with none, the
    /// chat stays where it opened.
    @State private var openingLast: Int?
    @State private var openingSettled = false
    @State private var newest: ChatNewest?

    init(chat:ChatSummary,key:SymmetricKey,cacheScope:String,cacheName:String,cacheEpoch:UInt64,initial:CachedChatMessages?,opening:CachedChatMessages?) {
        self.chat=chat;self.key=key;self.cacheScope=cacheScope;self.cacheName=cacheName;self.cacheEpoch=cacheEpoch
        self.initial=initial;self.opening=opening
        let cutoff = ChatDeletions.cached(chat.archive.path)[chat.id] ?? 0
        let shown = Self.visibleMessages(opening?.messages ?? [], after: cutoff)
        _messages = State(initialValue: shown)
        _openingLast = State(initialValue: shown.last?.id)
        _loadedMonthNames=State(initialValue:opening?.months ?? [])
        _monthVersions=State(initialValue:opening?.monthVersions ?? [:])
        _readingPosition = State(initialValue: ChatReadingPosition(id: opening?.position))
        _appliedCutoff=State(initialValue:cutoff)
        _restored=State(initialValue:false)
    }
    private func remember() {
        guard isCurrentPage,historyComplete || !messages.isEmpty else{return}
        let snapshot=CachedChatMessages(messages:messages,months:loadedMonthNames,position:readingPosition.id,monthVersions:monthVersions)
        ChatPageCache.shared.save(snapshot.openingWindow(),scope:cacheScope,name:cacheName+":opening-v1",epoch:cacheEpoch)
        // A partially restored opening screen must never replace complete history.
        if historyComplete {ChatPageCache.shared.save(snapshot,scope:cacheScope,name:cacheName,epoch:cacheEpoch)}
    }

    private var isCurrentPage:Bool {
        cacheEpoch==ChatPageCache.shared.epoch && cacheScope==ChatPageCache.scope(model.identity,generation:model.contentGeneration)
    }
    private func checkCurrentPage() throws {
        try Task.checkCancellation()
        guard isCurrentPage else{throw CancellationError()}
    }

    /// Compare history and determine stale height entries off the main thread.
    /// The table receives a cheap revision instead of comparing every message.
    private func publish(_ rows:[ChatMessage],position:Int?=nil) async throws {
        let previous=messages
        let update=try await ChatArchives.background(priority:previous.isEmpty ? .userInitiated:.utility) { () throws -> (Bool,Set<Int>) in
            guard previous != rows else{return (false,[])}
            guard !previous.isEmpty else{return (true,[])}
            var oldRows:[Int:(ChatMessage,Date?)]=[:]
            for (index,row) in previous.enumerated() {
                try Task.checkCancellation()
                oldRows[row.id]=(row,index>0 ? previous[index-1].time:nil)
            }
            var invalid=Set(oldRows.keys)
            for (index,row) in rows.enumerated() {
                try Task.checkCancellation()
                if let old=oldRows[row.id],old.0==row,old.1==(index>0 ? rows[index-1].time:nil) {invalid.remove(row.id)}
            }
            return (true,invalid)
        }
        try checkCurrentPage()
        if messages.isEmpty {readingPosition.id=position}
        if update.0 {invalidatedHeightIDs=update.1;messages=rows;messageRevision &+= 1}
        if !openingSettled, let last=rows.last?.id {
            if let shown=openingLast, last>shown {newest=ChatNewest(id:last)}
            if openingLast.map({last>$0}) ?? true {openingLast=last}
        }
    }

    private var currentChat: ChatSummary { avatarSource ?? chat }
    private var earlierMonth:String? {
        guard historyComplete else{return nil}
        let oldest=loadedMonthNames.min()
        return currentChat.months.first {month in
            !loadedMonthNames.contains(month) && (oldest.map{month < $0} ?? true)
        }
    }
    private var hasEarlier:Bool {earlierMonth != nil}

    private var canvas: Color { colorScheme == .dark ? Color(white: 0.07) : Color(white: 0.93) }

    var body: some View {
        ChatMessageTable(
            messages: messages,
            revision:messageRevision,
            invalidatedHeightIDs:invalidatedHeightIDs,
            chat: currentChat,
            key: key,
            model: model,
            readingPosition: readingPosition,
            canLoadEarlier: hasEarlier,
            loading: loading,
            refreshedCover: refreshedCover,
            jump: jump,
            newest: newest,
            onAttachment: { selectedAttachment = $0 },
            onNote: { openNote = $0 },
            onEarlier: { await loadMonth(waitForRefresh: true) },
            onNewer: {
                guard pageVisible, !pullingNewer else { return }
                pullingNewer = true
                defer { pullingNewer = false }
                await refreshChat()
            }
        )
        .equatable()
        .overlay { if loading && messages.isEmpty { ProgressView() } }
        .overlay(alignment: .top) {
            if let failure { Text(failure).foregroundStyle(.red).padding(8).background(canvas) }
        }
        .nodeOfflineBar()
        .overlay(alignment: .bottom) {
            if pullingNewer { ProgressView().padding(12) }
        }
        .sheet(isPresented: $searching) {
            ChatSearchSheet(chat: currentChat, key: key) { hit in Task { await show(hit) } }
        }
        .sheet(item: $selectedAttachment) { attachment in
            ChatAttachmentViewer(attachment: attachment, archive: chat.archive, key: key)
                .onDisappear {
                    refreshedCover = ChatCoverRefresh(id: attachment.id)
                }
        }
        .sheet(item: $openNote) { note in
            ChatNoteSheet(items: note.items ?? [], archive: chat.archive, key: key)
        }
        .task {await openChat()}
        .background(canvas)
        .navigationTitle(chat.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {pageVisible=true}
        .onDisappear {pageVisible=false;refreshTask?.cancel();earlierTask?.cancel();remember()}
        .onChange(of:scenePhase){_,phase in if phase != .active {remember()}}
        .task(id: "\(scenePhase):\(restored)") {
            guard scenePhase == .active,restored else { return }
            while !Task.isCancelled {
                await refreshChat()
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
            }
        }
        // Beside the loop above, so a slow avatar file never delays its checks.
        .task(id: avatarIndex) {await refreshAvatars()}
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { searching = true } label: { Label(L("Search"), systemImage: "magnifyingglass") }.disabled(!restored)
                    NavigationLink {
                        ChatAttachmentsView(archives:[chat.archive],keys:[chat.archive.path:key],conversationID:chat.id)
                    } label: {
                        Label(L("Attachments"), systemImage: "paperclip")
                    }
                } label: { Image(systemName: "ellipsis").foregroundStyle(.primary) }
                .accessibilityLabel(L("More actions for {0}", chat.name))
            }
        }
    }

    /// Load the months between the oldest one shown and the result's, then scroll to it.
    private func show(_ hit: ChatSearchHit) async {
        if !historyComplete || loadedMonthNames.isEmpty || (!loadedMonthNames.contains(hit.month) && hit.month > (loadedMonthNames.min() ?? "")) {
            await refreshChat()
        }
        while let oldest = loadedMonthNames.min(), hit.month < oldest, earlierMonth != nil {
            let count = loadedMonthNames.count
            await loadMonth(waitForRefresh: true)
            if loadedMonthNames.count == count { return }
        }
        guard messages.contains(where: { $0.id == hit.message.id }) else { return }
        jump = ChatJump(id: hit.message.id)
    }

    nonisolated private static func visibleMessages(_ rows: [ChatMessage], after cutoff: Int64) -> [ChatMessage] {
        guard cutoff > 0 else { return rows }
        return rows.filter { ($0.time?.timeIntervalSince1970 ?? 0) > Double(cutoff) }
    }

    private struct OpenedMonth:Sendable {let month:String;let version:String;let data:Data}
    private func openNewestMonth() async throws -> OpenedMonth? {
        guard let identity=model.identity,let month=currentChat.months.first else{return nil}
        let client=DriveClient(identity:identity,backups:true)
        let name=ChatArchives.monthName(currentChat,month:month)
        guard let object=try await client.backupObject(at:chat.archive.path+"/"+name+".enc") else{throw HouseholdError(L("This file is not in the backup yet."))}
        let data=try await ChatArchives.open(object,name:name,key:key,with:client)
        try checkCurrentPage()
        return OpenedMonth(month:month,version:object.contentID,data:data)
    }

    private func openChat() async {
        guard !restored else{return}
        loading=true
        defer{loading=false;restored=true}
        let cutoff=ChatDeletions.cached(chat.archive.path)[chat.id] ?? 0
        appliedCutoff=cutoff
        do {
            var preview=opening
            var saved=initial
            var newest:OpenedMonth?
            if preview==nil {
                preview=await ChatPageCache.shared.load(CachedChatMessages.self,scope:cacheScope,name:cacheName+":opening-v1")
                try checkCurrentPage()
                if let preview {
                    loadedMonthNames=preview.months;monthVersions=preview.monthVersions
                    try await publish(Self.visibleMessages(preview.messages,after:cutoff),position:preview.position)
                    await Task.yield()
                }
            }
            // Messages already on this phone show before the node is asked. A chat
            // last opened before the opening snapshot existed has only its full
            // history cached; asking the node first left it on a spinner for as
            // long as a busy node took to answer.
            if saved==nil {saved=await ChatPageCache.shared.load(CachedChatMessages.self,scope:cacheScope,name:cacheName,priority:messages.isEmpty ? .userInitiated:.utility)}
            try checkCurrentPage()
            if preview==nil,saved==nil {
                newest=try await openNewestMonth()
                if let newest {
                    let latest=try await ChatArchives.background {
                        try Self.visibleMessages(ChatArchives.latestMessages(from:newest.data,startingAt:ChatArchives.messageBase(newest.month)),after:cutoff)
                    }
                    try await publish(latest)
                    loadedMonthNames=[newest.month];monthVersions=[newest.month:newest.version]
                    preview=CachedChatMessages(messages:latest,months:loadedMonthNames,position:readingPosition.id,monthVersions:monthVersions)
                    remember()
                    await Task.yield()
                }
            }
            let newestMatches=newest.map{!$0.version.isEmpty && saved?.monthVersions[$0.month]==$0.version} ?? false
            if let saved,preview==nil || newestMatches || (preview?.months==saved.months && preview?.monthVersions==saved.monthVersions) {
                let restored=try await ChatArchives.background(priority:.utility) {
                    let names=Dictionary(saved.months.map{(ChatArchives.messageBase($0)/1_000_000,$0)},uniquingKeysWith:{first,_ in first})
                    var pages:[String:[ChatMessage]]=[:]
                    for row in saved.messages {
                        try Task.checkCancellation()
                        if let month=names[row.id/1_000_000] {pages[month,default:[]].append(row)}
                    }
                    return (Self.visibleMessages(saved.messages,after:cutoff),pages)
                }
                try await publish(restored.0,position:saved.position)
                loadedMonthNames=saved.months;monthVersions=saved.monthVersions;monthPages=restored.1
            } else {
                let opened:OpenedMonth?
                if let newest {opened=newest}else{opened=try await openNewestMonth()}
                if let opened {
                    let all=try await ChatArchives.background(priority:.utility) {
                        try ChatArchives.messages(from:opened.data,startingAt:ChatArchives.messageBase(opened.month))
                    }
                    let visible=try await ChatArchives.background(priority:.utility) {Self.visibleMessages(all,after:cutoff)}
                    try await publish(visible)
                    loadedMonthNames=[opened.month];monthVersions=[opened.month:opened.version];monthPages=[opened.month:all]
                } else {loadedMonthNames=[];monthVersions=[:];monthPages=[:]}
            }
            try checkCurrentPage()
            historyComplete=true
            remember()
        } catch is CancellationError {} catch {failure=chatFailure(error)}
    }

    /// Revalidate the month list before fetching newer messages. Avatars follow
    /// in refreshAvatars, so their file never holds messages back.
    private func refreshIndex() async throws -> Int64 {
        guard let identity = model.identity else { throw CancellationError() }
        let client = DriveClient(identity: identity, backups: true)
        let cutoffs = try await ChatDeletions.read(chat.archive.path, client: client)
        let cutoff = cutoffs[chat.id] ?? ChatDeletions.cached(chat.archive.path)[chat.id] ?? 0
        if cutoff != appliedCutoff {
            let previous=messages
            let visible=try await ChatArchives.background(priority:.utility) {Self.visibleMessages(previous,after:cutoff)}
            try await publish(visible)
            appliedCutoff=cutoff
            remember()
        }
        guard let index = try await client.backupObject(at: chat.archive.path + "/index.json.enc") else {throw HouseholdError(L("This file is not in the backup yet."))}
        guard index.contentID.isEmpty || index.contentID != (avatarSource ?? chat).archive.index.contentID else { return cutoff }
        let archive = ChatArchive(path: chat.archive.path, keyFile: chat.archive.keyFile, index: index)
        let data = try await ChatArchives.open(index,name:"index.json",key:key,with:client)
        let id = chat.id
        let updated = try await ChatArchives.loadSummaries(from:data,archive:archive,client:client,avatars:currentChat.senderAvatars).first { $0.id==id }
        try checkCurrentPage()
        avatarSource = updated
        avatarIndex = data
        return ChatDeletions.cached(chat.archive.path)[chat.id] ?? cutoff
    }

    private func refreshAvatars() async {
        guard isCurrentPage,let data=avatarIndex,let source=avatarSource,let identity=model.identity else{return}
        do {
            let client=DriveClient(identity:identity,backups:true)
            if let images=try await ChatArchives.loadAvatars(from:data,archive:source.archive,key:key,client:client) {
                let id=chat.id
                let updated=try await ChatArchives.background {
                    try ChatArchives.summaries(from:data,archive:source.archive,avatars:images).first{$0.id==id}
                }
                try checkCurrentPage()
                // A newer index read meanwhile names its own avatars.
                guard avatarIndex==data else{return}
                avatarSource=updated
            }
            avatarIndex=nil
        } catch is CancellationError {} catch {failure=chatFailure(error)}
    }

    private func refreshChat() async {
        guard restored,isCurrentPage else{return}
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
        guard !loading, let identity=model.identity else{return}
        loading=true
        // The first refresh after opening is the last load that may move the
        // chat to newly arrived messages; later ones keep the reader's place.
        defer{loading=false;openingSettled=true}
        do {
            let cutoff = try await refreshIndex()
            let client=DriveClient(identity:identity,backups:true)
            // Keep the oldest loaded month even when a new month appears.
            let oldest=loadedMonthNames.min() ?? currentChat.months.first ?? ""
            let months=currentChat.months.filter{$0 >= oldest}
            var pages:[String:[ChatMessage]]=[:]
            var versions:[String:String]=[:]
            var changed = !historyComplete || loadedMonthNames != months || appliedCutoff != cutoff
            for month in months {
                let name=ChatArchives.monthName(currentChat,month:month)
                guard let object=try await client.backupObject(at:chat.archive.path+"/"+name+".enc") else{throw HouseholdError(L("This file is not in the backup yet."))}
                if !object.contentID.isEmpty,monthVersions[month]==object.contentID,let cached=monthPages[month] {
                    pages[month]=cached
                } else {
                    changed=true
                    let data=try await ChatArchives.open(object,name:name,key:key,with:client)
                    let base=ChatArchives.messageBase(month)
                    pages[month]=try await ChatArchives.background(priority:.utility){try ChatArchives.messages(from:data,startingAt:base)}
                }
                versions[month]=object.contentID
            }
            try checkCurrentPage()
            if changed {
                let loaded=pages
                let refreshed=try await ChatArchives.background(priority:.utility) {Self.visibleMessages(months.reversed().flatMap{loaded[$0] ?? []},after:cutoff)}
                try await publish(refreshed)
                monthPages=pages;monthVersions=versions;loadedMonthNames=months;appliedCutoff=cutoff;historyComplete=true
                remember()
            }
            failure = nil
        } catch is CancellationError {} catch {failure=chatFailure(error)}
    }

    private func loadMonth(waitForRefresh:Bool=false) async {
        guard restored,historyComplete else{return}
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
            let cutoff = try await refreshIndex()
            guard let month=earlierMonth else{return}
            let name=ChatArchives.monthName(currentChat,month:month)
            let path=chat.archive.path+"/"+name+".enc"
            let client = DriveClient(identity: identity, backups: true)
            guard let object = try await client.backupObject(at: path) else {
                throw HouseholdError(L("This month of the chat is not in the backup listing. Pull to refresh Synced devices."))
            }
            let data = try await ChatArchives.open(object,name:name,key:key,with:client)
            // Earlier months go above; ids stay unique and ascending.
            let base = ChatArchives.messageBase(month)
            let earlier = try await ChatArchives.background {
                try ChatArchives.messages(from: data, startingAt: base)
            }
            let previous=messages
            let combined=try await ChatArchives.background(priority:.utility) {Self.visibleMessages(earlier+previous,after:cutoff)}
            try await publish(combined)
            monthPages[month]=earlier;monthVersions[month]=object.contentID;appliedCutoff=cutoff
            loadedMonthNames.append(month)
            remember()
        } catch is CancellationError {} catch {
            failure = chatFailure(error)
        }
    }
}


/// Updated by the table without invalidating the SwiftUI page as it scrolls.
private final class ChatReadingPosition {
    var id: Int?
    init(id: Int? = nil) { self.id = id }
}

/// Scroll the table to one message; a new value repeats a jump to the same one.
/// Newer messages arrived while the chat was opening; show the newest.
private struct ChatNewest: Equatable {
    let id: Int
}

private struct ChatJump: Equatable {
    let id: Int
    let token = UUID()
}

private struct ChatSearchHit: Identifiable, Sendable {
    let message: ChatMessage
    let month: String
    var id: Int { message.id }
}

/// Searches one conversation. Its months are read newest first, once, when the
/// first term is typed; later terms filter what has been read.
private struct ChatSearchSheet: View {
    let chat: ChatSummary
    let key: SymmetricKey
    let open: (ChatSearchHit) -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searched: [ChatSearchHit] = []
    @State private var checked = 0
    @State private var started = false
    @State private var failure: String?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var finished: Bool { checked >= chat.months.count || failure != nil }
    private var hits: [ChatSearchHit] {
        guard !term.isEmpty else { return [] }
        return searched.filter { $0.message.bubbleText(inGroup: chat.isRoom).localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        NavigationStack {
            List {
                if let failure { Text(failure).foregroundStyle(.red) }
                if started && !finished {
                    Label { Text(L("Searching messages · {0} of {1} months checked", checked, chat.months.count)) }
                        icon: { ProgressView() }
                        .foregroundStyle(.secondary)
                }
                ForEach(hits) { hit in
                    Button { open(hit); dismiss() } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(hit.message.fromMe ? L("Me") : hit.message.sender.isEmpty ? chat.name : hit.message.sender)
                                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                                Spacer()
                                if let time = hit.message.time {
                                    Text(time.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Text(hit.message.bubbleText(inGroup: chat.isRoom)).lineLimit(3)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .overlay {
                if !term.isEmpty && hits.isEmpty && finished && failure == nil {
                    ContentUnavailableView(L("No results"), systemImage: "magnifyingglass", description: Text(L("No messages match “{0}”.", term)))
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Search this chat"))
            .navigationTitle(chat.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } } }
            .onChange(of: term) { _, value in if !value.isEmpty { started = true } }
            .task(id: started) { if started { await load() } }
        }
    }

    private func load() async {
        guard let identity = model.identity else { return }
        let client = DriveClient(identity: identity, backups: true)
        let cutoff = ChatDeletions.cached(chat.archive.path)[chat.id] ?? 0
        do {
            for month in chat.months {
                let name = ChatArchives.monthName(chat, month: month)
                guard let object = try await client.backupObject(at: chat.archive.path + "/" + name + ".enc") else {
                    throw HouseholdError(L("This file is not in the backup yet."))
                }
                let data = try await ChatArchives.open(object, name: name, key: key, with: client)
                // The same ids the chat page gives these messages, so a result can be found there.
                let base=ChatArchives.messageBase(month)
                let previous=searched
                let rows=try await ChatArchives.background {
                    try previous+ChatArchives.messages(from:data,startingAt:base).reversed()
                        .filter{cutoff<=0 || ($0.time?.timeIntervalSince1970 ?? 0)>Double(cutoff)}
                        .map{ChatSearchHit(message:$0,month:month)}
                }
                try Task.checkCancellation()
                searched=rows
                checked += 1
            }
        } catch is CancellationError {} catch { failure = error.localizedDescription }
    }
}

private struct ChatCoverRefresh: Equatable {
    let id: String
    let revision = UUID()
}

private struct ChatMessageTable: UIViewControllerRepresentable, Equatable {
    let messages: [ChatMessage]
    let revision:UInt64
    let invalidatedHeightIDs:Set<Int>
    let chat: ChatSummary
    let key: SymmetricKey
    let model: AppModel
    let readingPosition: ChatReadingPosition
    let canLoadEarlier: Bool
    let loading: Bool
    let refreshedCover: ChatCoverRefresh?
    let jump: ChatJump?
    let newest: ChatNewest?
    let onAttachment: (ChatAttachment) -> Void
    let onNote: (ChatMessage) -> Void
    let onEarlier: () async -> Void
    let onNewer: () async -> Void

    nonisolated static func == (lhs:Self,rhs:Self)->Bool {
        lhs.revision==rhs.revision && lhs.chat.archive.index.contentID==rhs.chat.archive.index.contentID &&
        lhs.chat.name==rhs.chat.name && lhs.chat.isRoom==rhs.chat.isRoom &&
        lhs.canLoadEarlier==rhs.canLoadEarlier && lhs.loading==rhs.loading &&
        lhs.refreshedCover==rhs.refreshedCover && lhs.jump==rhs.jump && lhs.newest==rhs.newest
    }

    func makeUIViewController(context: Context) -> ChatMessageTableController {
        ChatMessageTableController(style: .plain)
    }

    func updateUIViewController(_ controller: ChatMessageTableController, context: Context) {
        controller.update(self)
    }
}

private final class ChatMessageTableController: UITableViewController {
    private enum ScrollAnchor {
        case top
        case message(Int, CGFloat)
        case bottom
    }

    private var content: ChatMessageTable?
    private var pendingAnchor: ScrollAnchor?
    private var heights: [Int: CGFloat] = [:]
    private var pullStart: CGPoint?
    private let earlierButton = UIButton(type: .system)
    private let scrollButtons = UIStackView()
    private let topButton = UIButton(type: .system)
    private let bottomButton = UIButton(type: .system)
    private var scrollButtonsCenter: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "message")
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.backgroundColor = .clear
        tableView.alwaysBounceVertical = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 84
        tableView.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
        earlierButton.setTitle(L("Load earlier messages"), for: .normal)
        earlierButton.frame.size.height = 48
        earlierButton.addTarget(self, action: #selector(loadEarlier), for: .touchUpInside)
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(loadEarlier), for: .valueChanged)
        refreshControl = refresh

        scrollButtons.axis = .vertical
        scrollButtons.spacing = 0
        scrollButtons.translatesAutoresizingMaskIntoConstraints = false
        for (button, image, label, action) in [
            (topButton, "arrow.up", L("Scroll to top"), #selector(scrollToTop)),
            (bottomButton, "arrow.down", L("Scroll to bottom"), #selector(scrollToBottom))
        ] {
            var configuration = UIButton.Configuration.plain()
            configuration.image = UIImage(systemName: image)
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            configuration.baseForegroundColor = UIColor.tintColor.withAlphaComponent(0.8)
            configuration.background.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.6)
            configuration.background.backgroundInsets = NSDirectionalEdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
            configuration.background.cornerRadius = 15
            configuration.cornerStyle = .fixed
            button.configuration = configuration
            button.accessibilityLabel = label
            button.addTarget(self, action: action, for: .touchUpInside)
            button.isHidden = true
            button.translatesAutoresizingMaskIntoConstraints = false
            scrollButtons.addArrangedSubview(button)
            let height = button.heightAnchor.constraint(equalToConstant: 44)
            height.priority = .defaultHigh
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 44),
                height
            ])
        }
        tableView.addSubview(scrollButtons)
        let center = scrollButtons.centerYAnchor.constraint(equalTo: tableView.frameLayoutGuide.centerYAnchor)
        scrollButtonsCenter = center
        NSLayoutConstraint.activate([
            scrollButtons.trailingAnchor.constraint(equalTo: tableView.frameLayoutGuide.trailingAnchor, constant: -6),
            center
        ])
    }

    func update(_ next: ChatMessageTable) {
        loadViewIfNeeded()
        let previous = content
        let oldMessages = previous?.messages ?? []
        let changed = previous == nil || previous?.revision != next.revision ||
            previous?.chat.archive.index.contentID != next.chat.archive.index.contentID
        let headerChanged = (tableView.tableHeaderView != nil) != next.canLoadEarlier
        let jumped = next.jump != nil && next.jump != previous?.jump
        let toNewest = next.newest != nil && next.newest != previous?.newest
        earlierButton.isEnabled = !next.loading
        guard changed || headerChanged || jumped || toNewest else {
            content = next
            if let refresh = next.refreshedCover, refresh != previous?.refreshedCover {
                for path in tableView.indexPathsForVisibleRows ?? []
                    where next.messages[path.row].attachment?.id == refresh.id {
                    if let cell = tableView.cellForRow(at: path) { configure(cell, at: path) }
                }
            }
            return
        }
        let anchor = visibleAnchor()
        let atBottom = isAtBottom
        content = next
        if headerChanged { tableView.tableHeaderView = next.canLoadEarlier ? earlierButton : nil }
        if next.messages.isEmpty {
            pendingAnchor = nil
        } else if oldMessages.isEmpty {
            pendingAnchor = next.readingPosition.id.map { .message($0, 0) } ?? .bottom
        } else if atBottom, oldMessages.last?.id != next.messages.last?.id {
            pendingAnchor = .bottom
        } else if let anchor {
            pendingAnchor = .message(anchor.id, anchor.offset)
        }
        if toNewest, !next.messages.isEmpty { pendingAnchor = .bottom }
        // A search result sits a little below the top, clear of the bar.
        if jumped, let id = next.jump?.id { pendingAnchor = .message(id, 80) }
        if changed {
            // The page computes content/timestamp changes in the background.
            // Touch only cached row heights here, not the complete history.
            if !heights.isEmpty {heights=heights.filter{!next.invalidatedHeightIDs.contains($0.key)}}
            tableView.reloadData()
        }
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollButtonsCenter?.constant = (tableView.adjustedContentInset.top - tableView.adjustedContentInset.bottom) / 2
        tableView.bringSubviewToFront(scrollButtons)
        defer { updateScrollButtons() }
        guard tableView.bounds.height > 0, let pendingAnchor, let messages = content?.messages,
              !messages.isEmpty else { return }
        self.pendingAnchor = nil
        tableView.layoutIfNeeded()
        switch pendingAnchor {
        case .top:
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: -tableView.adjustedContentInset.top), animated: false)
        case .bottom:
            tableView.scrollToRow(at: IndexPath(row: messages.count - 1, section: 0), at: .bottom, animated: false)
            tableView.layoutIfNeeded()
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: bottomOffset), animated: false)
        case .message(let id, let offset):
            var low=0,high=messages.count
            while low<high {let middle=(low+high)/2;if messages[middle].id<id {low=middle+1}else{high=middle}}
            let row=min(low,messages.count-1)
            let path = IndexPath(row: row, section: 0)
            tableView.scrollToRow(at: path, at: .top, animated: false)
            tableView.layoutIfNeeded()
            let target = tableView.rectForRow(at: path).minY - tableView.adjustedContentInset.top - offset
            let y = min(bottomOffset, max(-tableView.adjustedContentInset.top, target))
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: y), animated: false)
        }
        rememberPosition()
    }

    private var bottomOffset: CGFloat {
        max(-tableView.adjustedContentInset.top,
            tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom)
    }

    private var isAtBottom: Bool { tableView.contentOffset.y >= bottomOffset - 24 }

    private func visibleAnchor() -> (id: Int, offset: CGFloat)? {
        guard let messages = content?.messages, let first = tableView.indexPathsForVisibleRows?.min(),
              messages.indices.contains(first.row) else { return nil }
        let top = tableView.contentOffset.y + tableView.adjustedContentInset.top
        return (messages[first.row].id, tableView.rectForRow(at: first).minY - top)
    }

    private func rememberPosition() {
        guard pendingAnchor == nil, let content, let first = tableView.indexPathsForVisibleRows?.min(),
              content.messages.indices.contains(first.row) else { return }
        content.readingPosition.id = content.messages[first.row].id
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        rememberPosition()
        updateScrollButtons()
    }

    private func updateScrollButtons() {
        let top = -tableView.adjustedContentInset.top
        let canScroll = content?.messages.isEmpty == false && bottomOffset > top + 1
        topButton.isHidden = !canScroll || tableView.contentOffset.y <= top + 1
        bottomButton.isHidden = !canScroll || tableView.contentOffset.y >= bottomOffset - 1
    }

    @objc private func scrollToTop() {
        pendingAnchor = .top
        view.setNeedsLayout()
    }

    @objc private func scrollToBottom() {
        pendingAnchor = .bottom
        view.setNeedsLayout()
    }

    @objc private func loadEarlier() {
        guard let content else { return }
        Task {
            await content.onEarlier()
            refreshControl?.endRefreshing()
        }
    }

    @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            pullStart = isAtBottom ? pan.location(in: tableView.window) : nil
        case .ended:
            defer { pullStart = nil }
            guard let start = pullStart, let content else { return }
            let end = pan.location(in: tableView.window)
            let dy = end.y - start.y
            if dy < -60, -dy > abs(end.x - start.x) { Task { await content.onNewer() } }
        case .cancelled, .failed: pullStart = nil
        default: break
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        content?.messages.count ?? 0
    }

    override func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let message = content?.messages[indexPath.row] else { return 84 }
        return heights[message.id] ?? (message.attachment == nil ? 84 : 200)
    }

    override func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.contentConfiguration = nil
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if let message = content?.messages[indexPath.row] { heights[message.id] = cell.bounds.height }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "message", for: indexPath)
        configure(cell, at: indexPath)
        return cell
    }

    private func configure(_ cell: UITableViewCell, at indexPath: IndexPath) {
        guard let content else { return }
        let message = content.messages[indexPath.row]
        let previousTime = indexPath.row > 0 ? content.messages[indexPath.row - 1].time : nil
        let chat = content.chat, key = content.key, model = content.model
        let onAttachment = content.onAttachment, onNote = content.onNote
        let coverRevision = content.refreshedCover.flatMap { $0.id == message.attachment?.id ? $0.revision : nil }
        let avatar = chat.avatar(for: message)
        let width = min(560, max(100, tableView.bounds.width - 112))
        cell.backgroundColor = .clear
        cell.contentConfiguration = UIHostingConfiguration {
            VStack(spacing: 16) {
                if let time = message.time, ChatDates.needsTimestamp(time, after: previousTime) {
                    Text(ChatDates.separator(time))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                ChatBubble(message: message, showSender: chat.isRoom, avatar: avatar,
                           fallbackName: message.sender.isEmpty ? chat.name : message.sender,
                           maxWidth: width, chat: chat, key: key, coverRevision: coverRevision, onAttachment: onAttachment,
                           onNote: { onNote(message) })
            }
            .environmentObject(model)
            .id(message.id)
        }
        .margins(.horizontal, 12)
        .margins(.vertical, 8)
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
    let coverRevision: UUID?
    let onAttachment: (ChatAttachment) -> Void
    let onNote: () -> Void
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
                        if let items=message.items {
                            ChatNoteCard(items: items, archive: chat.archive, key: key, onOpen: onNote)
                        } else if let attachment=message.attachment {
                            ChatAttachmentBubble(attachment: attachment, archive: chat.archive, key: key,
                                                 revision: coverRevision, onOpen: onAttachment)
                        } else {
                            VStack(alignment:.leading,spacing:4) {
                                Text(message.linkedBubbleText(inGroup:showSender)).textSelection(.enabled)
                                    .tint(Color(red:0x57/255,green:0x6B/255,blue:0x95/255))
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


/// A WeChat note in its bubble, drawn like WeChat's own card: the first line as
/// the title, the next two as a summary, up to four of its pictures and videos,
/// and "Note". A tap opens the whole note (ChatNoteSheet). Android: ChatNoteCard.
private struct ChatNoteCard: View {
    let items: [ChatNoteItem]
    let archive: ChatArchive
    let key: SymmetricKey
    let onOpen: () -> Void

    var body: some View {
        let lines = items.compactMap(\.text).flatMap { $0.components(separatedBy: .newlines) }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let media = items.filter { $0.kind == "image" || $0.kind == "video" }.prefix(4)
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                if let title = lines.first { Text(title).lineLimit(1) }
                if lines.count > 1 {
                    Text(lines.dropFirst().joined(separator: "\n")).font(.subheadline)
                        .foregroundStyle(.secondary).lineLimit(2)
                }
                if !media.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(media.enumerated()), id: \.offset) { _, item in
                            Group {
                                if let attachment = item.attachment {
                                    ChatGalleryPreview(attachment: attachment, archive: archive, key: key)
                                } else {
                                    Color(.secondarySystemFill)
                                }
                            }
                            .frame(width: 53, height: 53).clipShape(RoundedRectangle(cornerRadius: 2))
                        }
                    }
                }
                Text(L("Note")).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 226, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The whole note, opened from its card. Its pictures open in the viewer above it.
private struct ChatNoteSheet: View {
    let items: [ChatNoteItem]
    let archive: ChatArchive
    let key: SymmetricKey
    @Environment(\.dismiss) private var dismiss
    @State private var selected: ChatAttachment?
    @State private var revision: UUID?

    var body: some View {
        NavigationStack {
            ScrollView {
                ChatNoteContent(items: items, archive: archive, key: key, revision: revision) { selected = $0 }
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle(L("Note")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Close")) { dismiss() } } }
            .sheet(item: $selected) { attachment in
                ChatAttachmentViewer(attachment: attachment, archive: archive, key: key)
                    .onDisappear { revision = UUID() }
            }
        }
    }
}

/// A WeChat note's blocks in order. Pictures, videos and files open like any
/// chat attachment; media the computer never saved (WeChat downloads a note's
/// media only when the note is opened) is named instead.
private struct ChatNoteContent: View {
    let items: [ChatNoteItem]
    let archive: ChatArchive
    let key: SymmetricKey
    let revision: UUID?
    let onOpen: (ChatAttachment) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if let attachment = item.attachment {
                    ChatAttachmentBubble(attachment: attachment, archive: archive, key: key,
                                         revision: revision, onOpen: onOpen)
                } else if let text = item.text, !text.isEmpty {
                    Text(ChatLinks.linked(text)).textSelection(.enabled)
                        .tint(Color(red: 0x57/255, green: 0x6B/255, blue: 0x95/255))
                } else if item.kind != "text" {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.kind == "image" ? L("[Photo]") : item.kind == "video" ? L("[Video]")
                             : (item.name.flatMap { $0.isEmpty ? nil : $0 } ?? L("[File]")))
                        Text(L("Not saved on the computer")).font(.caption).foregroundStyle(.secondary)
                    }
                }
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
    @State private var gridView = true
    let cacheScope:String
    let cacheName:String
    let cacheEpoch:UInt64
    @State private var cachedGallery:CachedChatGallery?
    @State private var restored:Bool
    @ObservedObject private var connection = NodeConnection.shared

    init(archives:[ChatArchive],keys:[String:SymmetricKey],conversationID:String?,cacheScope:String,cacheName:String,cacheEpoch:UInt64,initial:CachedChatGallery?) {
        self.archives=archives;self.keys=keys;self.conversationID=conversationID
        self.cacheScope=cacheScope;self.cacheName=cacheName;self.cacheEpoch=cacheEpoch
        _items=State(initialValue:initial?.items ?? []);_loading=State(initialValue:initial==nil)
        _cachedGallery=State(initialValue:initial);_restored=State(initialValue:initial != nil)
    }

    private var shown:[ChatGalleryItem] {
        let visible = items.filter { item in
            ChatDeletions.allows(item.attachment,archive:item.archive.path,conversation:conversationID) &&
            (conversationID==nil || item.attachment.conversation_id==conversationID || item.attachment.conversation_ids?.contains(conversationID ?? "")==true)
        }
        return ChatGalleryItem.preferringOriginals(visible).filter { item in
            query.isEmpty || item.attachment.userName.localizedCaseInsensitiveContains(query)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            if let failure { Text(failure).foregroundStyle(.red) }
            if gridView {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(shown) { item in
                            attachmentButton(item, grid: true)
                        }
                    }
                    .padding(16)
                }
            } else {
                List {
                    ForEach(shown) { item in
                        attachmentButton(item, grid: false)
                    }
                }
                .listStyle(.plain)
            }
        }
        .overlay {
            if loading && items.isEmpty { ProgressView() }
            else if !loading && shown.isEmpty && failure==nil && !connection.offline { ContentUnavailableView(L("No attachments in this backup yet"),systemImage:"paperclip") }
        }
        .navigationTitle(L("Attachments")).navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .searchable(text:$query,prompt:L("Search"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { gridView.toggle() } label: {
                    Label(gridView ? L("List view") : L("Grid view"),
                          systemImage: gridView ? "list.bullet" : "square.grid.2x2")
                }
            }
        }
        .task {
            if !restored {
                if let saved=await ChatPageCache.shared.load(CachedChatGallery.self,scope:cacheScope,name:cacheName) {cachedGallery=saved;items=saved.items;loading=false}
                guard !Task.isCancelled else{return};restored=true
            }
            await load()
        }.refreshableWhileVisible { if restored {await load()} }
        .sheet(item:$selected) { item in if let key=keys[item.archive.path] { ChatAttachmentViewer(attachment:item.attachment,archive:item.archive,key:key) } }
    }

    private func attachmentButton(_ item: ChatGalleryItem, grid: Bool) -> some View {
        Button { selected = item } label: {
            if grid {
                VStack(alignment: .leading, spacing: 6) {
                    ChatGalleryPreview(attachment: item.attachment, archive: item.archive, key: keys[item.archive.path])
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(item.attachment.userName).font(.subheadline).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.attachment.userDetails).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                HStack(spacing: 12) {
                    ChatGalleryPreview(attachment: item.attachment, archive: item.archive, key: keys[item.archive.path])
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.attachment.userName).lineLimit(2)
                        Text(item.attachment.userDetails).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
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
                failure=chatFailure(error)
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

private struct ChatGalleryPreview: View {
    let attachment: ChatAttachment
    let archive: ChatArchive
    let key: SymmetricKey?
    @EnvironmentObject private var model: AppModel
    @State private var image: UIImage?
    @State private var loading = false

    var body: some View {
        Color(.secondarySystemFill)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if loading {
                    ProgressView()
                } else {
                    Image(systemName: attachment.kind == "image" ? "photo" : attachment.kind == "video" ? "video" : attachment.kind == "audio" ? "waveform" : "doc")
                        .font(.title2).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .overlay {
                if attachment.kind == "video", image != nil {
                    Image(systemName: "play.circle.fill").font(.title2)
                        .foregroundStyle(.white, .black.opacity(0.35))
                }
            }
            .accessibilityHidden(true)
            .task(id: "\(attachment.sha256):\(attachment.preview?.sha256 ?? ""):\(attachment.weChatThumbnail?.sha256 ?? "")") {
                guard let key, let identity = model.identity else { return }
                loading = true
                defer { loading = false }
                do {
                    let client = DriveClient(identity: identity, backups: true)
                    let cover = try await ChatAttachmentFiles.shared.cover(attachment, archive: archive, key: key, client: client)
                    guard !Task.isCancelled, identity.cacheIdentity == model.identity?.cacheIdentity else { return }
                    image = cover
                } catch is CancellationError {} catch { image = nil }
            }
    }
}

private struct ChatAttachmentBubble: View {
    let attachment: ChatAttachment
    let archive: ChatArchive
    let key: SymmetricKey
    let revision: UUID?
    let onOpen: (ChatAttachment) -> Void
    @EnvironmentObject private var model: AppModel
    @State private var image: UIImage?
    @State private var loading=false
    @State private var failure=false
    var body: some View {
        Button { onOpen(attachment) } label: {
            // Photos take a fixed box before they decode: the catalog has no
            // dimensions, and a bubble that grew on load pushed the rows around.
            // A video with WeChat's cover takes the same box, with a play badge.
            if (attachment.preview ?? attachment).isImage || attachment.weChatThumbnail?.isImage == true {
                Color(.secondarySystemFill).frame(width:180,height:180)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                        else if loading { ProgressView() }
                        else { Image(systemName:failure ? "arrow.clockwise" : attachment.kind=="video" ? "play.rectangle" : "photo").font(.title2).foregroundStyle(.secondary) }
                    }
                    .overlay {
                        if attachment.kind=="video", image != nil {
                            Image(systemName:"play.circle.fill").font(.system(size:44))
                                .foregroundStyle(.white, .black.opacity(0.35))
                        }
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
        .task(id: "\(attachment.sha256):\(attachment.preview?.sha256 ?? ""):\(attachment.weChatThumbnail?.sha256 ?? ""):\(revision?.uuidString ?? "")") {
            if archive.isWeChat && attachment.weChatThumbnail == nil { image = nil; return }
            guard (attachment.preview ?? attachment).isImage || attachment.weChatThumbnail?.isImage == true,
                  let identity = model.identity else { return }
            loading=true;defer{loading=false}
            do {
                let client=DriveClient(identity:identity,backups:true)
                let preview = try await ChatAttachmentFiles.shared.cover(attachment, archive: archive, key: key, client: client)
                guard !Task.isCancelled, identity.cacheIdentity == model.identity?.cacheIdentity else { return }
                image = preview
            } catch is CancellationError {} catch {failure=true}
        }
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
    @State private var reloadedAfterReset=false
    @State private var received:Int64=0
    @State private var sharing=false
    @State private var lease:MediaCacheLease?
    @State private var placeholder:UIImage?
    private var shown:ChatAttachment {attachment.userFile ?? attachment}
    var body: some View {
        NavigationStack {
            Group {
                if let url {
                    if VLCVideoView.supports(shown.fileName) {
                        VLCVideoView(file: url, cover: nil).id(url)
                    } else if shown.format != "wechat-dat",QLPreviewController.canPreview(url as NSURL) {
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
                } else if shown.kind == "video" {
                    Color.clear.overlay { VideoLoadingSpinner(color: .primary) }
                } else if shown.kind == "image" {
                    Group {
                        if let placeholder {
                            Image(uiImage: placeholder).resizable().scaledToFit()
                        } else {
                            Color.clear
                        }
                    }
                    .overlay(alignment: .bottom) {
                        MediaPreparationProgress(progress: shown.size > 0 ? Double(received) / Double(shown.size) : nil, tint: .primary)
                    }
                } else {
                    Color.clear
                        .overlay { VideoLoadingSpinner(color: .primary, label: L("Loading…")) }
                        .overlay(alignment: .bottom) {
                            MediaPreparationProgress(progress: shown.size > 0 ? Double(received) / Double(shown.size) : nil, tint: .primary)
                        }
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
                } catch is CancellationError {
                    // Not this viewer closing but the app's own state moving under the
                    // load (the cache was cleared, the connection was reset): nothing for
                    // the person to act on, so load again once. A second one means the
                    // drive itself changed, and the screen behind is about to reload.
                    guard !Task.isCancelled else { return }
                    if reloadedAfterReset { failure=L("Attachment unavailable for this message") }
                    else { reloadedAfterReset=true; reload+=1 }
                } catch {failure=error.localizedDescription}
            }
            .task(id:shown.id+":"+shown.sha256) {
                placeholder=nil
                guard shown.kind == "image", let identity = model.identity else { return }
                do {
                    let client=DriveClient(identity:identity,backups:true)
                    let cover=try await ChatAttachmentFiles.shared.cover(attachment,archive:archive,key:key,client:client)
                    guard !Task.isCancelled,identity.cacheIdentity==model.identity?.cacheIdentity else { return }
                    placeholder=cover
                } catch is CancellationError {} catch {}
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

/// A lost connection with the node now Offline is shown by the Offline row,
/// which clears itself on recovery; an error here could not be acted on.
@MainActor
private func chatFailure(_ error: Error) -> String? {
    NodeConnection.shared.explains(error) ? nil : error.localizedDescription
}
