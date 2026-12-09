import SwiftUI
import UIKit

enum FileBrowserEntry: Identifiable, Equatable {
    case file(DriveObject)
    case connection(NetworkDrive)
    case network(NetworkEntry)

    var id: String {
        switch self {
        case .file(let object): object.id
        case .connection(let drive): "network-drive-" + drive.id
        case .network(let entry): entry.id
        }
    }
}

struct FileBrowserReveal {
    let id: String
    let token = UUID()
}

private struct FileBrowserVisibilityKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

private struct FileBrowserRowKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    /// UIKit supplies visibility for hosted cells. Other views use their
    /// existing SwiftUI scroll visibility callbacks.
    var fileBrowserCellVisible: Bool? {
        get { self[FileBrowserVisibilityKey.self] }
        set { self[FileBrowserVisibilityKey.self] = newValue }
    }
    /// The hosted cell's position in the list, for work that should follow
    /// display order. SwiftUI starts the cells' tasks in no particular order
    /// (measured: a screenful of covers was asked for bottom-up).
    var fileBrowserCellRow: Int? {
        get { self[FileBrowserRowKey.self] }
        set { self[FileBrowserRowKey.self] = newValue }
    }
}

struct FileBrowserCollection<Row: View>: UIViewControllerRepresentable {
    let entries: [FileBrowserEntry]
    let grid: Bool
    var reveal: FileBrowserReveal? = nil
    var refresh: (() async -> Void)? = nil
    var visibility: ((FileBrowserEntry, Bool) -> Void)? = nil
    /// The visible rows and the scroll direction, reported when the settled
    /// window changes. Lets a browser warm one screen further along.
    var window: ((Int, Int, Int) -> Void)? = nil
    var swipe: ((FileBrowserEntry) -> UISwipeActionsConfiguration?)? = nil
    var rowState: (FileBrowserEntry) -> AnyHashable = { _ in 0 }
    @ViewBuilder let row: (FileBrowserEntry) -> Row

    func makeUIViewController(context: Context) -> FileBrowserCollectionController {
        FileBrowserCollectionController(grid: grid)
    }

    func updateUIViewController(_ controller: FileBrowserCollectionController, context: Context) {
        controller.refresh = refresh
        controller.visibility = visibility
        controller.window = window
        controller.swipe = swipe
        controller.rowState = rowState
        controller.rowConfiguration = { entry, visibility in
            let configuration = UIHostingConfiguration {
                FileBrowserHostedRow(visibility: visibility, row: row(entry))
                    .id(entry.id)
            }
            return grid ? configuration.margins(.all, 0)
                : configuration.margins(.horizontal, 16).margins(.vertical, 8)
        }
        controller.update(entries, reveal: reveal)
    }

    static func dismantleUIViewController(_ controller: FileBrowserCollectionController, coordinator: ()) {
        controller.stopVisibleRows()
    }
}

@MainActor
final class FileBrowserCellVisibility: ObservableObject {
    @Published private(set) var row: Int?
    private(set) var displayedRow: Int?
    private var publishScheduled = false

    func setDisplayedRow(_ row: Int?) {
        displayedRow = row
        guard self.row != row, !publishScheduled else { return }
        publishScheduled = true
        // UIKit can report display changes during updateUIViewController.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            publishScheduled = false
            if self.row != displayedRow { self.row = displayedRow }
        }
    }
}

private struct FileBrowserHostedRow<Row: View>: View {
    @ObservedObject var visibility: FileBrowserCellVisibility
    let row: Row

    var body: some View {
        row.environment(\.fileBrowserCellVisible, visibility.row != nil)
            .environment(\.fileBrowserCellRow, visibility.row)
    }
}

private final class FileBrowserCell: UICollectionViewListCell {
    private(set) var visibility = FileBrowserCellVisibility()
    var entry: FileBrowserEntry?
    var rowState: AnyHashable?

    override func prepareForReuse() {
        super.prepareForReuse()
        visibility.setDisplayedRow(nil)
        contentConfiguration = nil
        visibility = FileBrowserCellVisibility()
        entry = nil
        rowState = nil
    }
}

final class FileBrowserCollectionController: UICollectionViewController {
    var refresh: (() async -> Void)?
    var visibility: ((FileBrowserEntry, Bool) -> Void)?
    var window: ((Int, Int, Int) -> Void)?
    var swipe: ((FileBrowserEntry) -> UISwipeActionsConfiguration?)?
    var rowState: ((FileBrowserEntry) -> AnyHashable)?
    var rowConfiguration: ((FileBrowserEntry, FileBrowserCellVisibility) -> UIContentConfiguration)?

    private let grid: Bool
    private var entries: [FileBrowserEntry] = []
    private var entriesByID: [String: FileBrowserEntry] = [:]
    private var pendingReveal: FileBrowserReveal?
    private var handledReveal: UUID?
    private var source: UICollectionViewDiffableDataSource<Int, String>!

    init(grid: Bool) {
        self.grid = grid
        super.init(collectionViewLayout: UICollectionViewFlowLayout())
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .interactive
        collectionView.allowsSelection = false
        collectionView.isPrefetchingEnabled = false
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        let registration = UICollectionView.CellRegistration<FileBrowserCell, String> { [weak self] cell, _, id in
            self?.configure(cell, id: id)
        }
        source = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, path, id in
            view.dequeueConfiguredReusableCell(using: registration, for: path, item: id)
        }
    }

    func update(_ next: [FileBrowserEntry], reveal: FileBrowserReveal?) {
        loadViewIfNeeded()
        if refresh != nil, collectionView.refreshControl == nil {
            let control = UIRefreshControl()
            control.addTarget(self, action: #selector(refreshListing), for: .valueChanged)
            collectionView.refreshControl = control
        }
        if let reveal, reveal.token != handledReveal {
            pendingReveal = reveal
            view.setNeedsLayout()
        }
        if entries != next {
            entries = next
            entriesByID = [:]
            var ids: [String] = []
            for entry in next where entriesByID[entry.id] == nil {
                entriesByID[entry.id] = entry
                ids.append(entry.id)
            }
            if ids != source.snapshot().itemIdentifiers {
                var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
                snapshot.appendSections([0])
                snapshot.appendItems(ids)
                source.apply(snapshot, animatingDifferences: false)
            }
        }
        // Selection, progress and metadata updates only touch cells on screen.
        for case let cell as FileBrowserCell in collectionView.visibleCells {
            if let id = cell.entry?.id { configure(cell, id: id) }
        }
    }

    private func configure(_ cell: FileBrowserCell, id: String) {
        guard let entry = entriesByID[id] else { return }
        let state = rowState?(entry)
        guard cell.entry != entry || cell.rowState != state || cell.contentConfiguration == nil else { return }
        cell.entry = entry
        cell.rowState = state
        cell.contentConfiguration = rowConfiguration?(entry, cell.visibility)
    }

    func stopVisibleRows() {
        window = nil
        for case let cell as FileBrowserCell in collectionView.visibleCells {
            stopDisplaying(cell)
        }
    }

    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let cell = cell as? FileBrowserCell, let id = source.itemIdentifier(for: indexPath) else { return }
        configure(cell, id: id)
        cell.visibility.setDisplayedRow(indexPath.row)
        if let entry = cell.entry { visibility?(entry, true) }
    }

    override func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let cell = cell as? FileBrowserCell else { return }
        stopDisplaying(cell)
    }

    private func stopDisplaying(_ cell: FileBrowserCell) {
        guard cell.visibility.displayedRow != nil else { return }
        cell.visibility.setDisplayedRow(nil)
        if let entry = cell.entry { visibility?(entry, false) }
        cell.contentConfiguration = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        reportWindow()
        guard let reveal = pendingReveal, collectionView.bounds.height > 0,
              let path = source.indexPath(for: reveal.id) else { return }
        pendingReveal = nil
        handledReveal = reveal.token
        if !collectionView.indexPathsForVisibleItems.contains(path) {
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        }
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        reportWindow()
    }

    /// The settled visible window, and which way it last moved. Reported only
    /// when the window changes, so a browser can warm one screen further in
    /// the scroll direction without asking on every scroll frame.
    private var windowFirst = -1
    private var windowCount = 0
    private var windowReportScheduled = false
    private func reportWindow() {
        guard window != nil, !windowReportScheduled else { return }
        windowReportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            windowReportScheduled = false
            reportSettledWindow()
        }
    }

    private func reportSettledWindow() {
        guard let window else { return }
        let rows = collectionView.indexPathsForVisibleItems.map(\.row).sorted()
        guard let first = rows.first, let last = rows.last, last >= first, first != windowFirst || last - first + 1 != windowCount else { return }
        let direction = first >= windowFirst ? 1 : -1
        windowFirst = first
        windowCount = last - first + 1
        window(first, windowCount, direction)
    }

    @objc private func refreshListing() {
        Task { [weak self] in
            await self?.refresh?()
            self?.collectionView.refreshControl?.endRefreshing()
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        if !grid {
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] path in
                guard let self, let id = source.itemIdentifier(for: path), let entry = entriesByID[id] else { return nil }
                return swipe?(entry)
            }
            return UICollectionViewCompositionalLayout.list(using: configuration)
        }
        return UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width - 32
            let count = max(1, Int((width + 14) / 118))
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(count)),
                                                                 heightDimension: .estimated(150)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(150)),
                repeatingSubitem: item, count: count)
            group.interItemSpacing = .fixed(14)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 16
            section.contentInsets = .init(top: 0, leading: 16, bottom: 24, trailing: 16)
            return section
        }
    }
}

struct FileBrowserLabel<Cover: View>: View {
    let name: String
    let detail: String?
    var location: String? = nil
    var modifiedAt: Date? = nil
    let isFolder: Bool
    let grid: Bool
    @ViewBuilder let cover: (CGFloat) -> Cover

    var body: some View {
        if grid {
            VStack(spacing: 6) {
                cover(104)
                Text(name).font(.caption).lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                if let location {
                    Text(location).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true).truncationMode(.middle).multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 12) {
                cover(38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).lineLimit(1)
                    if detail != nil || modifiedAt != nil {
                        HStack(spacing: 4) {
                            if let detail { Text(detail) }
                            if let modifiedAt {
                                if detail != nil { Text("·") }
                                Text(modifiedAt, style: .date)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let location {
                        Text(location).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                if isFolder {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
        }
    }
}
