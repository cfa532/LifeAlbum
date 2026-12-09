import AVFoundation
import Combine

/// Playback and backup share the app's idle timer; retiring a pager page must
/// not let the phone sleep while its replacement is already playing.
@MainActor
final class MediaPlaybackActivity: ObservableObject {
    static let shared = MediaPlaybackActivity()
    @Published private(set) var isPlaying = false
    private var players: Set<UUID> = []

    func setPlaying(_ playing: Bool, for id: UUID) {
        let changed = playing ? players.insert(id).inserted : players.remove(id) != nil
        guard changed else { return }
        // UIKit player updates can arrive during a SwiftUI render. Publish on
        // the next main-actor turn and use the latest set of playback owners.
        Task { @MainActor in
            let active = !players.isEmpty
            if isPlaying != active { isPlaying = active }
        }
    }
}

@MainActor
final class GalleryPlaybackObserver {
    private let id = UUID()
    private var player: AVPlayer?
    private var observation: NSKeyValueObservation?

    func observe(_ player: AVPlayer?) {
        guard self.player !== player else { return }
        observation?.invalidate()
        self.player = player
        refresh()
        observation = player?.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    private func refresh() {
        // Waiting for bytes is still playback intent. Pause/end/dismiss releases it.
        let playing = player.map { $0.timeControlStatus != .paused && $0.currentItem?.status != .failed } ?? false
        MediaPlaybackActivity.shared.setPlaying(playing, for: id)
    }
}
