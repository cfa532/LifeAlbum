import AVKit
import SwiftUI

struct NetworkEntryThumbnail: View {
    let source: NetworkMediaSource
    @ObservedObject var store: NetworkPreviewStore
    @State private var image: UIImage?
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill().frame(width: 60, height: 60).clipped()
            } else {
                Image(systemName: source.entry.symbol).font(.system(size: 26)).foregroundStyle(.tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if image != nil && (source.entry.folder || source.entry.isVideo) {
                Image(systemName: source.entry.folder ? "folder.fill" : "play.fill")
                    .font(.caption2).foregroundStyle(.white).padding(4).background(.black.opacity(0.6), in: Circle()).padding(3)
            }
        }
        .frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: source.cacheKey) {
            image = store.cached(source)
            if image == nil { image = await store.preview(source) }
        }
    }
}

struct NetworkMediaViewer: View {
    let source: NetworkMediaSource
    @ObservedObject var store: NetworkPreviewStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    var body: some View {
        NavigationStack {
            Group {
                if source.entry.isImage { NetworkProgressivePhoto(source: source, cover: store.cached(source)) }
                else { NetworkStreamingVideo(source: source, cover: store.cached(source)) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
            .navigationTitle(source.entry.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } } }
        }
        .onChange(of: model.identity?.cacheIdentity) { _, value in if value != source.scope { dismiss() } }
    }
}

private struct NetworkProgressivePhoto: View {
    let source: NetworkMediaSource
    let cover: UIImage?
    @State private var image: UIImage?
    @State private var progress: Double = 0
    @State private var loading = true
    @State private var error = ""
    @State private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1
    var body: some View {
        ZStack {
            if let shown = image ?? cover {
                Image(uiImage: shown).resizable().scaledToFit()
                    .scaleEffect(scale * magnification)
                    .gesture(MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
                        .onEnded { scale = min(5, max(1, scale * $0.magnification)) })
                    .onTapGesture(count: 2) { withAnimation { scale = scale == 1 ? 2 : 1 } }
                    .accessibilityLabel(source.entry.name)
            }
            VStack {
                Spacer()
                if loading { ProgressView(value: progress).tint(.white).padding().background(.black.opacity(0.6)) }
                if !error.isEmpty { Text(error).foregroundStyle(.white).padding().background(.black.opacity(0.7)) }
            }
        }.clipped()
        .task {
            loading = true
            defer { loading = false }
            do {
                guard source.entry.size > 0 && source.entry.size <= 128 * 1024 * 1024 else {
                    throw HouseholdError(L("This image is too large to preview."))
                }
                let decoder = NetworkImageDecoder()
                var offset: Int64 = 0
                while offset < source.entry.size {
                    let part = try await source.read(offset: offset, count: offset == 0 ? 65536 : 524288)
                    offset += Int64(part.count)
                    let next = await decoder.append(part, final: offset == source.entry.size, pixels: 4096)
                    try Task.checkCancellation()
                    if let next { image = next }
                    progress = Double(offset) / Double(source.entry.size)
                }
                if image == nil { throw HouseholdError(L("This picture could not be loaded from your node.")) }
            } catch is CancellationError {} catch { self.error = L(error.localizedDescription) }
        }
    }
}

private struct NetworkStreamingVideo: View {
    let source: NetworkMediaSource
    let cover: UIImage?
    @State private var player: AVPlayer?
    @State private var loading = true
    @State private var playing = false
    @State private var error = ""
    var body: some View {
        ZStack {
            NetworkNativePlayer(player: player)
            if !playing, let cover {
                Image(uiImage: cover).resizable().scaledToFit().allowsHitTesting(false)
            }
            if loading { ProgressView().tint(.white).controlSize(.large).allowsHitTesting(false) }
            if !error.isEmpty { Text(error).foregroundStyle(.white).multilineTextAlignment(.center).padding().background(.black.opacity(0.8)) }
        }
        .task {
            let ext = (source.entry.name as NSString).pathExtension.lowercased()
            guard !["mkv", "webm", "avi"].contains(ext) else {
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
                loading = current.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }
        .onDisappear { player?.pause() }
    }
}

private struct NetworkNativePlayer: UIViewControllerRepresentable {
    let player: AVPlayer?
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController(); controller.player = player
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause(); controller.player = nil
    }
}
