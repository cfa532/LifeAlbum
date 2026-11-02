import CryptoKit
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

    private var archives: [ChatArchive] { ChatArchives.archives(for: app, in: model.backupObjects) }
    /// Reload when an archive is added, removed or replaced.
    private var loadKey: String {
        archives.map { $0.path + ":" + $0.index.contentID + ":" + $0.keyFile.contentID }.joined(separator: "|") + "#\(reload)"
    }

    private var shown: [ChatSummary] {
        let sorted = chats.sorted { ($0.lastTime ?? .distantPast) > ($1.lastTime ?? .distantPast) }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(term) || $0.lastPreview.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        List {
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
            if loaded && archives.isEmpty && failure == nil {
                ContentUnavailableView {
                    Label(L("No {0} chats backed up", app.name), systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text(L("Chats are backed up from a computer where {0} is installed. They appear here after the first backup.", app.name))
                }
            } else if loaded && !query.isEmpty && shown.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if !loaded {
                ProgressView()
            }
        }
        .searchable(text: $query, prompt: L("Search chats"))
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .refreshable { await model.refreshBackups() }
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

    private func load() async {
        failure = nil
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
                found += try ChatArchives.summaries(from: index, archive: archive)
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

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.15))
                if chat.isRoom {
                    Image(systemName: "person.2.fill").foregroundStyle(Color.accentColor)
                } else {
                    Text(String(chat.name.prefix(1))).font(.headline).foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 44, height: 44)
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

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    if loadedMonths < chat.months.count {
                        Button(L("Load earlier messages")) { Task { await loadMonth() } }
                            .disabled(loading)
                            .padding(.vertical, 8)
                    }
                    if let failure { Text(failure).foregroundStyle(.red).padding() }
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if index == 0 || !Calendar.current.isDate(message.time ?? .distantPast, inSameDayAs: messages[index - 1].time ?? .distantPast) {
                            Text(message.time.map(ChatDates.day) ?? "")
                                .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                        }
                        ChatBubble(message: message, showSender: chat.isRoom)
                            .id(message.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .overlay { if loading && messages.isEmpty { ProgressView() } }
            .task {
                guard loadedMonths == 0 else { return }
                await loadMonth()
                if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .navigationTitle(chat.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func loadMonth() async {
        guard !loading, loadedMonths < chat.months.count else { return }
        loading = true
        defer { loading = false }
        failure = nil
        let name = ChatArchives.monthName(chat, month: chat.months[loadedMonths])
        let path = chat.archive.path + "/" + name + ".enc"
        do {
            guard let object = model.backupObjects.first(where: { $0.path == path }),
                  let client = model.client(for: object) else {
                throw HouseholdError(L("This month of the chat is not in the backup listing. Pull to refresh Synced devices."))
            }
            let data = try ChatCrypto.open(try await ChatArchives.read(object, with: client), name: name, key: key)
            // Earlier months go above; ids stay unique and ascending.
            let earlier = try ChatArchives.messages(from: data, startingAt: (messages.first?.id ?? 0) - 1_000_000)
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

    var body: some View {
        HStack {
            if message.fromMe { Spacer(minLength: 48) }
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 2) {
                if showSender && !message.fromMe && !message.sender.isEmpty {
                    Text(message.sender).font(.caption).foregroundStyle(.secondary)
                }
                if message.type == 10000 {
                    Text(message.text).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(message.displayText)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(message.fromMe ? Color.accentColor.opacity(0.2) : Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 14))
                }
                if let time = message.time {
                    Text(time, style: .time).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !message.fromMe { Spacer(minLength: 48) }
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
}
