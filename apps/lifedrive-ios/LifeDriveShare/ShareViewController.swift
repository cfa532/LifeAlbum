import UIKit
import UniformTypeIdentifiers

/// Receives what another app shared and hands it to the main app.
///
/// All this extension does is copy each file into the shared container under
/// the sending app's name; the app turns that into a drive upload the next
/// time it runs, which is where the resumable transfer machinery already
/// lives. Nothing here retries: iOS can dismiss the extension at any moment,
/// so a copy either landed or the user shares again.
final class ShareViewController: UIViewController {

    private let statusLabel = UILabel()
    private let doneButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: 320, height: 190)

        let heading = UILabel()
        heading.text = L("LifeDrive")
        heading.font = Self.boldFont(.title3)
        heading.textAlignment = .center

        statusLabel.text = L("Receiving files…")
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0

        doneButton.setTitle(L("Done"), for: .normal)
        doneButton.titleLabel?.font = Self.boldFont(.body)
        doneButton.isEnabled = false
        doneButton.addTarget(self, action: #selector(finish), for: .touchUpInside)

        spinner.startAnimating()

        let stack = UIStackView(arrangedSubviews: [heading, statusLabel, spinner, doneButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        Task { await receive() }
    }

    /// The one signal about where the share came from. A missing value simply
    /// files everything under a generic folder instead of failing the share.
    private var hostBundleIdentifier: String? {
        let selector = NSSelectorFromString("_hostBundleIdentifier")
        guard let context = extensionContext, context.responds(to: selector) else { return nil }
        return context.perform(selector).takeUnretainedValue() as? String
    }

    private func receive() async {
        let folder = SharedInbox.folderName(hostBundleID: hostBundleIdentifier)
        let attachments = (extensionContext?.inputItems ?? []).compactMap { ($0 as? NSExtensionItem)?.attachments ?? [] }
            .flatMap { $0 }
        guard !attachments.isEmpty else {
            setStatus(L("Nothing to save. LifeDrive receives files, not text or links."))
            return
        }
        var saved = 0
        var failed = 0
        for provider in attachments {
            if await receive(provider, folder: folder) { saved += 1 } else { failed += 1 }
        }
        if saved > 0 {
            setStatus(L("Saved {0} file{1} to {2} in Files.", saved, saved == 1 ? "" : "s", folder)
                      + L(" Upload runs when LifeDrive opens.") + (failed > 0 ? L(" {0} could not be read.", failed) : ""))
        } else {
            setStatus(L("None of the shared items could be read as files."))
        }
    }

    /// A file URL is taken as the item itself; anything else that is still
    /// data (a photo from Photos arrives as an image provider) is asked for a
    /// file representation.
    private func receive(_ provider: NSItemProvider, folder: String) async -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = await loadItemURL(provider), FileManager.default.fileExists(atPath: url.path) {
                return record(url, folder: folder, name: url.lastPathComponent)
            }
        }
        guard let type = fileType(of: provider) else { return false }
        let name = provider.suggestedName.map { Self.withExtension($0, type) }
            ?? Self.fallbackName(type)
        // The representation's temporary file is deleted as soon as the
        // provider's completion handler returns, so the copy happens inside it.
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: self.record(url, folder: folder, name: name))
            }
        }
    }

    private func record(_ url: URL, folder: String, name: String) -> Bool {
        (try? SharedInbox.receive(url, folder: folder, name: name)) != nil
    }

    private func loadItemURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                switch item {
                case let url as URL:
                    continuation.resume(returning: url)
                case let data as Data:
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                default:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// The first registered type that is file content rather than a URL or
    /// pure text, which is what `loadFileRepresentation` can write for us.
    private func fileType(of provider: NSItemProvider) -> String? {
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier),
                  type.conforms(to: .data),
                  !type.conforms(to: .url) else { continue }
            return identifier
        }
        return nil
    }

    private static func withExtension(_ name: String, _ identifier: String) -> String {
        guard !name.contains("."),
              let ext = UTType(identifier)?.preferredFilenameExtension, !ext.isEmpty else { return name }
        return "\(name).\(ext)"
    }

    /// The timestamp avoids ":" and "/" because the node refuses them in names.
    private static func fallbackName(_ identifier: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let ext = UTType(identifier)?.preferredFilenameExtension.map { ".\($0)" } ?? ""
        return L("Shared {0}{1}", formatter.string(from: Date()), ext)
    }

    private static func boldFont(_ style: UIFont.TextStyle) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style)
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(.traitBold) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    private func setStatus(_ text: String) {
        spinner.stopAnimating()
        spinner.isHidden = true
        statusLabel.text = text
        doneButton.isEnabled = true
    }

    @objc private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
