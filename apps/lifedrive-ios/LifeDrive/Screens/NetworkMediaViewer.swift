import AVKit
import SwiftUI

struct VideoLoadingSpinner: View {
    var color: Color = .white
    var label: String = L("Loading video")
    var body: some View {
        ProgressView().controlSize(.large).tint(color)
            .accessibilityLabel(label)
            .allowsHitTesting(false)
    }
}

/// Byte progress becomes an activity indicator while the complete image decodes.
struct MediaPreparationProgress: View {
    let progress: Double?
    var tint: Color = .white
    private var rendering: Bool { (progress ?? 0) >= 1 }
    var body: some View {
        ProgressView(value: rendering ? nil : progress).progressViewStyle(.linear).tint(tint)
            .accessibilityLabel(L(rendering ? "Rendering…" : "Downloading…"))
            .allowsHitTesting(false)
    }
}

struct NetworkEntryThumbnail: View {
    let source: NetworkMediaSource
    @ObservedObject var store: NetworkPreviewStore
    var size: CGFloat = 38
    @State private var image: UIImage?
    @Environment(\.fileBrowserCellVisible) private var cellVisible
    @Environment(\.fileBrowserCellRow) private var cellRow
    var body: some View {
        FileCoverArtwork(cover: image, kind: source.entry.folder ? "folder" : source.entry.isImage ? "image" : source.entry.isVideo ? "video" : source.entry.isAudio ? "audio" : source.entry.contentType.conforms(to: .pdf) ? "pdf" : "file", size: size)
        .accessibilityHidden(true)
        .task(id: "\(source.cacheKey):\(store.revision):\(cellVisible ?? true)") {
            guard cellVisible != false else { return }
            guard !source.entry.folder else { image = nil; return }
            image = await store.preview(source, rank: cellRow ?? Int.max)
        }
    }
}

/// Media content for the shared Files pager. It controls which page may read or
/// play; only the transport differs from personal Files.
struct NetworkMediaPage: View {
    let source: NetworkMediaSource
    @ObservedObject var store: NetworkPreviewStore
    let active: Bool
    @State private var cover: UIImage?
    var body: some View {
        Group {
            if source.entry.isImage { NetworkProgressivePhoto(source: source, store: store, cover: cover, active: active) }
            else { NetworkStreamingVideo(source: source, cover: cover, active: active) }
        }
        .task(id: source.cacheKey) { cover = store.cached(source) }
        .onChange(of: active) { _, active in if !active { source.discardBufferedReads() } }
        .onDisappear { source.discardBufferedReads() }
    }
}

private struct NetworkProgressivePhoto: View {
    let source: NetworkMediaSource
    let store: NetworkPreviewStore
    let cover: UIImage?
    let active: Bool
    @State private var image: UIImage?
    @State private var progress: Double = 0
    @State private var loading = true
    @State private var error = ""
    @State private var complete = false
    var body: some View {
        ZStack {
            Color.clear.ignoresSafeArea()
            ZoomableImage(image: image ?? cover)
                .ignoresSafeArea()
                .accessibilityLabel(source.entry.name)
            VStack {
                Spacer()
                if active && loading { MediaPreparationProgress(progress: progress) }
                if !error.isEmpty { Text(error).foregroundStyle(.white).padding().background(.black.opacity(0.7)) }
            }
        }.clipped()
        .task(id: active) {
            guard active, !complete else { return }
            loading = true
            progress = 0
            error = ""
            defer { loading = false }
            do {
                guard source.entry.size > 0 && source.entry.size <= 128 * 1024 * 1024 else {
                    throw HouseholdError(L("This image is too large to preview."))
                }
                let decoder = NetworkImageDecoder()
                var offset: Int64 = 0
                while offset < source.entry.size {
                    // One read carries as much as the node allows: a 7 MB photo is one trip, not fifteen.
                    let part = try await source.read(offset: offset, count: NetworkReadLimit.value)
                    offset += Int64(part.count)
                    progress = Double(offset) / Double(source.entry.size)
                    let next = await decoder.append(part, final: offset == source.entry.size, pixels: 4096)
                    try Task.checkCancellation()
                    if offset == source.entry.size && next == nil {
                        throw HouseholdError(L("This picture could not be loaded from your node."))
                    }
                    if let next { image = next }
                }
                guard let image else { throw HouseholdError(L("This picture could not be loaded from your node.")) }
                complete = true
                loading = false
                await store.rememberOriginal(image, for: source)
            } catch is CancellationError {} catch { self.error = L(error.localizedDescription) }
        }
    }
}

private struct NetworkStreamingVideo: View {
    let source: NetworkMediaSource
    let cover: UIImage?
    let active: Bool
    @State private var player: AVPlayer?
    @State private var loading = true
    @State private var playing = false
    @State private var error = ""
    var body: some View {
        #if DEBUG && canImport(MobileVLCKit)
        if active && VLCVideoView.supports(source.entry.name) {
            VLCVideoView(size: source.entry.size, cover: cover) {
                { offset, count in try await source.read(offset: offset, count: count) }
            }
            .id(source.id)
            .ignoresSafeArea()
        } else {
            nativePlayer
        }
        #else
        nativePlayer
        #endif
    }

    private var nativePlayer: some View {
        ZStack {
            Color.clear.ignoresSafeArea()
            GalleryVideoPlayer(player: player).ignoresSafeArea()
            if !playing, let cover {
                Image(uiImage: cover).resizable().scaledToFit().allowsHitTesting(false)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.white).multilineTextAlignment(.center).padding().background(.black.opacity(0.8)) }
        }
        .overlay {
            if source.entry.isVideo && active && loading && error.isEmpty { VideoLoadingSpinner() }
        }
        .overlay(alignment: .bottom) {
            if source.entry.isAudio && active && loading && error.isEmpty { MediaPreparationProgress(progress: 1) }
        }
        .task(id: active) {
            guard active else { return }
            playing = false; loading = true; error = ""
            let ext = (source.entry.name as NSString).pathExtension.lowercased()
            guard !["mkv", "webm", "avi", "wmv", "flv"].contains(ext) else {
                loading = false; error = L("This video format cannot stream on this iPhone yet. MP4 and MOV videos can stream without a full download.")
                return
            }
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? AVAudioSession.sharedInstance().setActive(true)
            let loader = NetworkVideoLoader(source: source)
            let asset = loader.asset()
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 5
            let current = AVPlayer(playerItem: item)
            player = current
            let (changes, changed) = AsyncStream<Void>.makeStream()
            let observations = [
                current.observe(\.timeControlStatus, options: [.initial, .new]) { _, _ in changed.yield() },
                item.observe(\.status, options: [.initial, .new]) { _, _ in changed.yield() }
            ]
            defer {
                observations.forEach { $0.invalidate() }; changed.finish()
                current.pause(); current.replaceCurrentItem(with: nil); loader.cancel()
                if player === current { player = nil }
            }
            current.play()
            for await _ in changes {
                if item.status == .failed {
                    loading = false
                    error = L("This video could not be loaded from your node.")
                    return
                }
                if current.timeControlStatus == .playing { playing = true }
                loading = item.status == .unknown || current.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }
        .onChange(of: active) { _, active in if !active { player?.pause() } }
        .onDisappear { player?.pause() }
    }
}
