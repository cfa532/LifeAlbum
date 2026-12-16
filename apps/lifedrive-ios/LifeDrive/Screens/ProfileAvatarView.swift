import SwiftUI
import UIKit
import PhotosUI
import ImageIO

/// The profile's immutable avatar CID changes when the user chooses a new photo.
struct ProfileAvatarView: View {
    @EnvironmentObject private var model: AppModel
    @State private var image: UIImage?
    let open: () -> Void
    private var name: String { model.profile?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    private var requestID: String { (model.identity?.cacheIdentity ?? "") + ":" + (model.profile?.avatarCID ?? "") }
    var body: some View {
        // The toolbar rebuilds this view on every return to the drive root, so
        // the decoded image comes from the shared cache rather than view state alone.
        let shown = image ?? model.profile.flatMap { ProfileAvatarCache.image($0.avatarCID) }
        Button(action: open) {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.14))
            if let image = shown {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let initial = name.first {
                Text(String(initial).uppercased()).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.accentColor)
            } else {
                Image(systemName: "person.fill").font(.system(size: 16)).foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name.isEmpty ? L("Profile") : name)
        .task(id: requestID) {
            image = nil
            let expected = requestID
            guard let cid = model.profile?.avatarCID, ProfileAvatarCache.image(cid) == nil,
                  let data = await ProfileAvatarCache.data(cid, client: model.client),
                  let decoded = await AvatarPhoto.decode(data, maxPixelSize: 1024),
                  !Task.isCancelled, expected == requestID else { return }
            ProfileAvatarCache.remember(decoded, cid: cid)
            image = decoded
        }
    }
}

struct AvatarViewer: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var choosingPhoto = false
    @State private var selection: PhotosPickerItem?
    @State private var draft: AvatarDraft?
    @State private var loading = false
    @State private var failure = ""
    var body: some View {
        Group {
            if let draft {
                AvatarCropEditor(photo: draft.image, cancel: { self.draft = nil }) { photo in
                    image = photo; self.draft = nil
                }
            } else {
                NavigationStack {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        if let image {
                            GeometryReader { geometry in
                                Image(uiImage: image).resizable().scaledToFit()
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                            }
                        } else {
                            Image(systemName: "person.crop.circle.fill").font(.system(size: 120)).foregroundStyle(.gray)
                        }
                        if loading { ProgressView().tint(.white) }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(L("Close")) { dismiss() } }
                        ToolbarItem(placement: .primaryAction) {
                            Button(L("Edit")) { choosingPhoto = true }.disabled(loading)
                        }
                    }
                    .toolbarColorScheme(.dark, for: .navigationBar)
                }
            }
        }
            .photosPicker(isPresented: $choosingPhoto, selection: $selection, matching: .images)
            .task { await model.refreshProfile(force: true) }
            .task(id: model.profile?.avatarCID) {
                image = nil
                // The close and edit controls remain available offline.
                guard let cid = model.profile?.avatarCID,
                      let data = await ProfileAvatarCache.data(cid, client: model.client) else { return }
                let decoded = await AvatarPhoto.decode(data, maxPixelSize: 2048)
                if !Task.isCancelled { image = decoded }
            }
            .onChange(of: selection) { _, item in
                guard let item else { return }
                loading = true
                Task {
                    defer { loading = false; selection = nil }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self),
                              let normalized = await AvatarPhoto.decode(data, maxPixelSize: 2048) else {
                            failure = L("That image could not be opened."); return
                        }
                        draft = AvatarDraft(image: normalized)
                    } catch { failure = error.localizedDescription }
                }
            }
            .alert(L("Profile"), isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })) {
                Button(L("OK")) { failure = "" }
            } message: { Text(failure) }
    }
}

/// Profile pictures by IPFS CID. A CID names immutable content, and choosing a
/// new photo changes the profile's CID, so a cached copy never goes stale.
/// Bytes live in Caches (the system may purge them; they are fetched again);
/// the small decoded toolbar image is kept in memory for this run.
enum ProfileAvatarCache {
    private static let images = NSCache<NSString, UIImage>()
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("profile-avatars", isDirectory: true)

    static func image(_ cid: String) -> UIImage? { cid.isEmpty ? nil : images.object(forKey: cid as NSString) }
    static func remember(_ image: UIImage, cid: String) { images.setObject(image, forKey: cid as NSString) }

    /// The photo's bytes from the local cache, else from the node, which are then cached.
    static func data(_ cid: String, client: DriveClient?) async -> Data? {
        guard DriveClient.validSharedCID(cid) else { return nil }
        let file = folder.appendingPathComponent(cid)
        if let saved = try? Data(contentsOf: file) { return saved }
        guard let client, let origin = await client.nodeURL(),
              let (data, response) = try? await NodeEndpoint.of(client.reachabilityNodeID).read(
                origin.appendingPathComponent("ipfs").appendingPathComponent(cid), action: { try await URLSession.shared.data(from: $0) }),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_500_000 else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return data
    }
}

private struct AvatarDraft: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct AvatarCropEditor: View {
    @EnvironmentObject private var model: AppModel
    let photo: UIImage
    let cancel: () -> Void
    let saved: (UIImage) -> Void
    @State private var zoom: CGFloat = 1
    @State private var settledZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero
    @State private var busy = false
    @State private var failure = ""

    private func clamped(_ value: CGSize, side: CGFloat, scale: CGFloat) -> CGSize {
        let base = max(side / photo.size.width, side / photo.size.height) * scale
        let x = abs(photo.size.width * base - side) / 2
        let y = abs(photo.size.height * base - side) / 2
        return CGSize(width: min(x, max(-x, value.width)), height: min(y, max(-y, value.height)))
    }
    private func save(side: CGFloat, base: CGFloat) {
        busy = true; failure = ""
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let cropped = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format).image { context in
            UIColor.black.setFill(); context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
            let ratio = 512 / side
            let size = CGSize(width: photo.size.width * base * zoom * ratio, height: photo.size.height * base * zoom * ratio)
            photo.draw(in: CGRect(x: (512 - size.width) / 2 + offset.width * ratio, y: (512 - size.height) / 2 + offset.height * ratio, width: size.width, height: size.height))
        }
        Task {
            defer { busy = false }
            guard let data = cropped.jpegData(compressionQuality: 0.85) else { failure = L("That image could not be opened."); return }
            if let error = await model.setAvatar(data) { failure = error }
            else { saved(cropped) }
        }

    }
    private func cropStage(side: CGFloat, base: CGFloat) -> some View {
        ZStack {
            Image(uiImage: photo).resizable()
                .frame(width: photo.size.width * base * zoom, height: photo.size.height * base * zoom)
                .offset(offset)
        }
        .frame(width: side, height: side)
        .background(.black)
        .clipped()
        .overlay { Color.black.opacity(0.5).mask { Rectangle().overlay { Circle().blendMode(.destinationOut) }.compositingGroup() }.allowsHitTesting(false) }
        .overlay { Circle().stroke(.white.opacity(0.8), lineWidth: 1).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .gesture(DragGesture().onChanged { value in
            offset = clamped(CGSize(width: settledOffset.width + value.translation.width, height: settledOffset.height + value.translation.height), side: side, scale: zoom)
        }.onEnded { _ in settledOffset = offset })
        .simultaneousGesture(MagnifyGesture().onChanged { value in
            zoom = min(5, max(0.25, settledZoom * value.magnification))
            offset = clamped(offset, side: side, scale: zoom)
        }.onEnded { _ in settledZoom = zoom; settledOffset = offset })
        .disabled(busy)
    }
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let side = max(1, min(geometry.size.width - 32, geometry.size.height - 140, 440))
                let base = max(side / photo.size.width, side / photo.size.height)
                VStack(spacing: 24) {
                    Spacer()
                    cropStage(side: side, base: base)
                    HStack {
                        Text(L("Zoom")).foregroundStyle(.white)
                        Slider(value: Binding(get: { zoom }, set: { value in
                            zoom = value; settledZoom = value
                            offset = clamped(offset, side: side, scale: zoom); settledOffset = offset
                        }), in: 0.25...5).disabled(busy)
                    }.frame(width: side)
                    if !failure.isEmpty { Text(failure).foregroundStyle(.red).padding(.horizontal) }
                    if busy { ProgressView().tint(.white) }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("Cancel"), action: cancel).disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("Save")) { save(side: side, base: base) }.disabled(busy)
                    }
                }
            }
            .background(.black)
            .navigationTitle(L("Adjust profile picture"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .interactiveDismissDisabled(busy)
        }
    }
}

/// Decode a bounded bitmap away from the UI thread, including EXIF orientation.
private enum AvatarPhoto {
    static func decode(_ data: Data, maxPixelSize: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                    kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: bitmap)
        }.value
    }
}
