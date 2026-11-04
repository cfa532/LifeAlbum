import CryptoKit
import ImageIO
import SwiftUI

/// Every backed-up conversation of one chat app, most recent first.
struct ChatListView: View {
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
        let sorted = chats.sorted { ($0.lastTime ?? .distantPast) > ($1.lastTime ?? .distantPast) }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(term) || $0.lastPreview.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        List {
            if let discoveryFailure { Text(discoveryFailure).foregroundStyle(.red) }
            if let failure { Text(failure).foregroundStyle(.red) }
            if !locked.isEmpty {
                Section {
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
                } footer: {
                    Text(L("Chats are encrypted on the computer with the password you chose there. This phone keeps the key in secure storage."))
                }
            }
            ForEach(shown, id: \.uniqueID) { chat in
                if let key = keys[chat.archive.path] {
                    NavigationLink { ChatView(chat: chat, key: key) } label: { ChatRow(chat: chat) }
                }
            }
        }
        .listStyle(.plain)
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
        .searchable(text: $query, prompt: L("Search chats"))
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .refreshable { await discover(); reload += 1 }
        .task(id: discoveryKey) { await discover() }
        .task(id: loadKey) { await load() }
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
        failure = nil
        if chats.isEmpty && locked.isEmpty { loaded = false }
        var found: [ChatSummary] = [], foundKeys: [String: SymmetricKey] = [:], foundLocked: [ChatArchive: ChatCrypto.KeyFile] = [:]
        for archive in archives {
            guard let client = model.client(for: archive.index) else { continue }
            do {
                let file = try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile, with: client))
                guard let key = ChatKeyStore.load(salt: file.salt) else {
                    foundLocked[archive] = file
                    continue
                }
                let index = try ChatCrypto.open(try await ChatArchives.read(archive.index, with: client), name: "index.json", key: key)
                found += try await Task.detached(priority: .userInitiated) {
                    try ChatArchives.summaries(from: index, archive: archive)
                }.value
                foundKeys[archive.path] = key
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
        }
        guard !Task.isCancelled else { return }
        chats = found
        keys = foundKeys
        locked = foundLocked
        loaded = true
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

private struct ChatRow: View {
    let chat: ChatSummary
    @State private var avatar: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.15))
                if let avatar {
                    Image(uiImage: avatar).resizable().scaledToFill()
                } else if chat.isRoom {
                    Image(systemName: "person.2.fill").foregroundStyle(Color.accentColor)
                } else {
                    Text(String(chat.name.prefix(1))).font(.headline).foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(chat.name).font(.body.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if let time = chat.lastTime {
                        Text(ChatDates.short(time)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(chat.lastPreview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .task(id: chat.avatar) {
            let data = chat.avatar
            avatar = await Task.detached(priority: .utility) {
                data.flatMap { ThumbnailStore.imagePreview(in: $0) }
            }.value
        }
    }
}

/// One conversation, opened at its newest month; earlier months load on demand.
struct ChatView: View {
    let chat: ChatSummary
    let key: SymmetricKey
    @EnvironmentObject private var model: AppModel
    @State private var messages: [ChatMessage] = []
    @State private var loadedMonths = 0
    @State private var loading = false
    @State private var failure: String?
    @Environment(\.colorScheme) private var colorScheme

    private var canvas: Color { colorScheme == .dark ? Color(white: 0.07) : Color(white: 0.93) }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        if loadedMonths < chat.months.count {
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
                            ChatBubble(message: message, showSender: chat.isRoom, avatar: chat.avatar(for: message),
                                       fallbackName: message.sender.isEmpty ? chat.name : message.sender,
                                       maxWidth: min(560, max(100, geometry.size.width - 112)))
                                .id(message.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                }
                .overlay { if loading && messages.isEmpty { ProgressView() } }
                .task {
                    guard loadedMonths == 0 else { return }
                    await loadMonth()
                    if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .background(canvas)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Label(L("Read only"), systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(Color(.secondarySystemBackground))
                .overlay(alignment: .top) { Divider() }
        }
        .navigationTitle(chat.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { UIPasteboard.general.string = chat.name } label: { Label(L("Copy"), systemImage: "doc.on.doc") }
                    Button(L("Load earlier messages")) { Task { await loadMonth() } }
                        .disabled(loading || loadedMonths >= chat.months.count)
                } label: { Image(systemName: "ellipsis").foregroundStyle(.primary) }
                .accessibilityLabel(L("More actions for {0}", chat.name))
            }
        }
    }

    private func loadMonth() async {
        guard !loading, loadedMonths < chat.months.count else { return }
        loading = true
        defer { loading = false }
        failure = nil
        let name = ChatArchives.monthName(chat, month: chat.months[loadedMonths])
        let path = chat.archive.path + "/" + name + ".enc"
        do {
            guard let identity = model.identity else { return }
            let client = DriveClient(identity: identity, backups: true)
            guard let object = try await client.backupObject(at: path) else {
                throw HouseholdError(L("This month of the chat is not in the backup listing. Pull to refresh Synced devices."))
            }
            let data = try ChatCrypto.open(try await ChatArchives.read(object, with: client), name: name, key: key)
            // Earlier months go above; ids stay unique and ascending.
            let base = (messages.first?.id ?? 0) - 1_000_000
            let earlier = try await Task.detached(priority: .userInitiated) {
                try ChatArchives.messages(from: data, startingAt: base)
            }.value
            try Task.checkCancellation()
            messages = earlier + messages
            loadedMonths += 1
        } catch {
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
                    Text(message.displayText)
                        .font(.body).foregroundStyle(message.fromMe ? Color.black : Color.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(fill, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(alignment: message.fromMe ? .topTrailing : .topLeading) {
                            ChatBubbleTail(outgoing: message.fromMe).fill(fill).frame(width: 6, height: 12)
                                .offset(x: message.fromMe ? 6 : -6, y: 14)
                        }
                }
                .frame(maxWidth: maxWidth, alignment: message.fromMe ? .trailing : .leading)
                if message.fromMe { ChatAvatar(data: avatar, name: "", fromMe: true) }
                if !message.fromMe { Spacer(minLength: 0) }
            }
        }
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
            image = nil
            let data = data
            let decoded = await Task.detached(priority: .utility) { data.flatMap(ChatAvatarImages.image) }.value
            guard !Task.isCancelled else { return }
            image = decoded
        }
    }
}

/// Share small decoded images across repeated messages without retaining full-size bitmaps.
private enum ChatAvatarImages {
    static let cache: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    static func image(_ data: Data) -> UIImage? {
        if let image = cache.object(forKey: data as NSData) { return image }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 160,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: pixels)
        cache.setObject(image, forKey: data as NSData, cost: pixels.bytesPerRow * pixels.height)
        return image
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
