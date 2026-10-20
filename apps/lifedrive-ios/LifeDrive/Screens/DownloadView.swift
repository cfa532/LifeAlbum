import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Owns a complete export until Photos or the document picker finishes with it.
/// Failed and cancelled downloads also release their temporary directory.
final class DownloadedFile: Sendable {
    let directory: URL
    let file: URL

    init(name: String) throws {
        let leaf = (name as NSString).lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else {
            throw HouseholdError(L("This file has an invalid name."))
        }
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lifedrive-download-\(UUID())", isDirectory: true)
        file = directory.appendingPathComponent(leaf)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct DownloadView: View {
    let object: DriveObject
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var downloaded: DownloadedFile?
    @State private var savingToPhotos = false
    @State private var status = L("Preparing download…")
    @State private var failure: String?
    @State private var permissionDenied = false
    @State private var attempt = 0

    private var photoResourceType: PHAssetResourceType? {
        let ext = (object.displayName as NSString).pathExtension
        let types = [UTType(filenameExtension: ext), UTType(mimeType: object.mediaType)].compactMap { $0 }
        if object.kind == "video" || types.contains(where: { $0.conforms(to: .movie) }) { return .video }
        if object.kind == "image" || types.contains(where: { $0.conforms(to: .image) }) { return .photo }
        return nil
    }

    var body: some View {
        Group {
            if let downloaded, photoResourceType == nil {
                DownloadToFilesPicker(file: downloaded.file) { saved in
                    if saved { model.showToast(L("Saved to Files.")) }
                    dismiss()
                }
            } else {
                NavigationStack {
                    VStack(spacing: 18) {
                        Text(object.displayName).font(.headline).multilineTextAlignment(.center)
                        Text(ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let failure {
                            Text(failure).multilineTextAlignment(.center).foregroundStyle(.red)
                            if permissionDenied {
                                Button(L("Open iPhone Settings")) {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                                }
                            }
                            Button(L("Try again")) { attempt += 1 }
                        } else {
                            ProgressView(status)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(L("Download"))
                    .navigationBarTitleDisplayMode(.inline)
                    .nodeOfflineBar()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { dismiss() } label: {
                                Image(systemName: "xmark")
                            }
                                .accessibilityLabel(failure == nil ? L("Cancel") : L("Close"))
                                .disabled(savingToPhotos)
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(savingToPhotos)
        .task(id: attempt) { await download() }
        .onChange(of: model.identity) { old, new in
            if old?.uid != new?.uid || old?.cacheIdentity != new?.cacheIdentity ||
                old?.household?.deviceID != new?.household?.deviceID { dismiss() }
        }
    }

    @MainActor
    private func download() async {
        failure = nil
        permissionDenied = false
        downloaded = nil
        let expected = model.identity
        var writingPhoto = false
        do {
            let type = photoResourceType
            if type != nil {
                status = L("Checking Photos access…")
                let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                try Task.checkCancellation()
                guard permission == .authorized || permission == .limited else {
                    permissionDenied = true
                    throw HouseholdError(L("Allow LifeDrive to add photos in iPhone Settings, then try again."))
                }
            }
            guard expected?.uid == model.identity?.uid,
                  expected?.cacheIdentity == model.identity?.cacheIdentity,
                  expected?.household?.deviceID == model.identity?.household?.deviceID else {
                throw CancellationError()
            }
            status = L("Downloading…")
            let copy = try await model.downloadCopy(of: object)
            try Task.checkCancellation()
            downloaded = copy
            guard let type else { return } // The system's Files save dialog takes over.
            status = L("Saving to Photos…")
            savingToPhotos = true
            writingPhoto = true
            defer { savingToPhotos = false }
            // Use the file resource so Photos receives original bytes and
            // metadata. Do not decode and recompress images through UIImage.
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = object.displayName
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: type, fileURL: copy.file, options: options)
            }
            model.showToast(L("Saved to Photos."))
            dismiss()
        } catch {
            downloaded = nil
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            failure = writingPhoto
                ? L("Photos could not save this file. It may use an unsupported format. {0}", error.localizedDescription)
                : error.localizedDescription
        }
    }
}

private struct DownloadToFilesPicker: UIViewControllerRepresentable {
    let file: URL
    let completion: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: (Bool) -> Void
        init(completion: @escaping (Bool) -> Void) { self.completion = completion }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completion(!urls.isEmpty)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            completion(false)
        }
    }
}
