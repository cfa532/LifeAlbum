import SwiftUI
import UIKit

/// The conversation list as a UIKit table, paged like Tweet-iOS's tweet list.
///
/// The SwiftUI `List` it replaces built every row when the screen opened: rows
/// sat inside a conditional, so SwiftUI had to evaluate all of them to count
/// them, and each new row started an avatar decode. The first scroll stalled
/// while ~200 rows were built at once. Here only `shownCount` rows exist in the
/// table, cells are reused, and the next page is added when the user nears the
/// bottom.
struct ChatListTable: UIViewControllerRepresentable {
    let rows: [ChatSummary]
    let cachedAvatars: [String: UIImage]
    /// Changes when the row set is replaced (a new search), which starts the
    /// table again at its first page.
    let resetToken: String
    let onSelect: (ChatSummary) -> Void
    let onRefresh: () async -> Void
    var onDelete: ((ChatSummary) -> Void)? = nil

    func makeUIViewController(context: Context) -> ChatListTableController {
        let controller = ChatListTableController()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: ChatListTableController, context: Context) {
        controller.onSelect = onSelect
        controller.onRefresh = onRefresh
        controller.onDelete = onDelete
        controller.update(rows: rows, avatars: cachedAvatars, resetToken: resetToken)
    }
}

final class ChatListTableController: UITableViewController {
    private static let pageSize = 30
    private static let loadMoreTriggerRows = 10

    var onSelect: ((ChatSummary) -> Void)?
    var onRefresh: (() async -> Void)?
    var onDelete: ((ChatSummary) -> Void)?
    private var rows: [ChatSummary] = []
    private var avatars: [String: UIImage] = [:]
    private var renderKeys: [RenderKey] = []
    private var resetToken: String?
    private var shownCount = 0
    private var paging = false

    /// What a cell shows. Comparing this, not `ChatSummary`, keeps the shared
    /// avatar table out of the per-update comparison.
    private struct RenderKey: Equatable {
        let id: String
        let name: String
        let preview: String
        let time: Date?
        let avatar: Int?
        let hasCachedAvatar: Bool
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(ChatTableViewCell.self, forCellReuseIdentifier: ChatTableViewCell.reuseIdentifier)
        tableView.rowHeight = 64
        tableView.estimatedRowHeight = 64
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 72, bottom: 0, right: 0)
        tableView.keyboardDismissMode = .onDrag
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(refresh(_:)), for: .valueChanged)
        refreshControl = refresh
    }

    func update(rows newRows: [ChatSummary], avatars newAvatars: [String: UIImage], resetToken token: String) {
        let keys = newRows.map {
            RenderKey(id: $0.uniqueID, name: $0.name, preview: $0.lastPreview, time: $0.lastTime,
                      avatar: $0.avatar?.hashValue, hasCachedAvatar: newAvatars[$0.uniqueID] != nil)
        }
        let reset = token != resetToken
        guard reset || keys != renderKeys else { return }
        rows = newRows; avatars = newAvatars; renderKeys = keys; resetToken = token
        shownCount = reset ? min(rows.count, Self.pageSize) : min(rows.count, max(shownCount, Self.pageSize))
        tableView.reloadData()
        if reset, shownCount > 0 { tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false) }
    }

    @objc private func refresh(_ control: UIRefreshControl) {
        Task { @MainActor in
            await onRefresh?()
            control.endRefreshing()
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shownCount }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ChatTableViewCell.reuseIdentifier, for: indexPath) as! ChatTableViewCell
        let chat = rows[indexPath.row]
        cell.configure(chat, cachedAvatar: avatars[chat.uniqueID])
        return cell
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard !paging, shownCount < rows.count, shownCount - 1 - indexPath.row < Self.loadMoreTriggerRows else { return }
        // Inserting from inside willDisplay mutates the table mid-layout; defer
        // both the count change and the insert so they stay in step.
        paging = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.paging = false
            let next = min(self.rows.count, self.shownCount + Self.pageSize)
            guard next > self.shownCount else { return }
            let added = (self.shownCount..<next).map { IndexPath(row: $0, section: 0) }
            self.shownCount = next
            self.tableView.insertRows(at: added, with: .none)
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onSelect?(rows[indexPath.row])
    }

    override func tableView(_ tableView:UITableView,trailingSwipeActionsConfigurationForRowAt indexPath:IndexPath)->UISwipeActionsConfiguration? {
        guard let onDelete,indexPath.row<rows.count else{return nil}
        let chat=rows[indexPath.row]
        let action=UIContextualAction(style:.destructive,title:L("Delete")){_,_,done in onDelete(chat);done(false)}
        let configuration=UISwipeActionsConfiguration(actions:[action]);configuration.performsFirstActionWithFullSwipe=false;return configuration
    }
}

final class ChatTableViewCell: UITableViewCell {
    static let reuseIdentifier = "ChatTableViewCell"
    private let avatarView = UIImageView()
    private let placeholder = UILabel()
    private let nameLabel = UILabel()
    private let timeLabel = UILabel()
    private let previewLabel = UILabel()
    private var shownID: String?
    private var decode: Task<Void, Never>?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator
        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.layer.cornerRadius = 22
        avatarView.backgroundColor = UIColor.tintColor.withAlphaComponent(0.15)
        placeholder.textAlignment = .center
        placeholder.textColor = .tintColor
        placeholder.font = .preferredFont(forTextStyle: .headline)
        nameLabel.font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold)
        timeLabel.font = .preferredFont(forTextStyle: .caption1)
        timeLabel.textColor = .secondaryLabel
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        previewLabel.font = .preferredFont(forTextStyle: .subheadline)
        previewLabel.textColor = .secondaryLabel
        for view in [avatarView, placeholder, nameLabel, timeLabel, previewLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            avatarView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            avatarView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 44),
            avatarView.heightAnchor.constraint(equalToConstant: 44),
            placeholder.centerXAnchor.constraint(equalTo: avatarView.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),
            nameLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12),
            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
            timeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 8),
            timeLabel.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            timeLabel.firstBaselineAnchor.constraint(equalTo: nameLabel.firstBaselineAnchor),
            previewLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            previewLabel.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            previewLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func prepareForReuse() {
        super.prepareForReuse()
        decode?.cancel(); decode = nil
    }

    func configure(_ chat: ChatSummary, cachedAvatar: UIImage?) {
        shownID = chat.uniqueID
        nameLabel.text = chat.name
        timeLabel.text = chat.lastTime.map(ChatDates.short)
        previewLabel.text = chat.lastPreview
        accessibilityLabel = [chat.name, chat.lastTime.map(ChatDates.short), chat.lastPreview].compactMap { $0 }.joined(separator: ", ")
        if let image = cachedAvatar ?? chat.avatar.flatMap(ChatAvatarImages.cached) {
            show(image, chat: chat)
            return
        }
        show(nil, chat: chat)
        guard let data = chat.avatar else { return }
        let id = chat.uniqueID
        decode = Task { [weak self] in
            let image = await Task.detached(priority: .utility) { ChatAvatarImages.image(data) }.value
            guard !Task.isCancelled, let self, self.shownID == id, let image else { return }
            self.show(image, chat: chat)
        }
    }

    private func show(_ image: UIImage?, chat: ChatSummary) {
        avatarView.image = image
        placeholder.isHidden = image != nil
        if image == nil {
            if chat.isRoom {
                placeholder.text = nil
                let symbol = UIImage(systemName: "person.2.fill")
                placeholder.attributedText = symbol.map { NSAttributedString(attachment: NSTextAttachment(image: $0.withTintColor(.tintColor))) }
            } else {
                placeholder.attributedText = nil
                placeholder.text = String(chat.name.prefix(1))
            }
        }
    }
}
