import AVFoundation
import MobileVLCKit
import SwiftUI

extension VLCByteReader: LePanVLCInput {}

struct VLCVideoView: UIViewControllerRepresentable {
    enum Source {
        case stream(size: Int64, prepare: @MainActor () async throws -> VLCByteReader.ReadRange)
        case file(URL)
    }

    let source: Source
    let cover: UIImage?

    init(size: Int64, cover: UIImage?, prepare: @escaping @MainActor () async throws -> VLCByteReader.ReadRange) {
        source = .stream(size: size, prepare: prepare)
        self.cover = cover
    }

    init(file: URL, cover: UIImage?) {
        source = .file(file)
        self.cover = cover
    }

    static func supports(_ name: String) -> Bool {
        ["mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "vob"].contains((name as NSString).pathExtension.lowercased())
    }

    func makeUIViewController(context: Context) -> PlayerController {
        PlayerController(source: source, cover: cover)
    }

    func updateUIViewController(_ controller: PlayerController, context: Context) {
        controller.cover.image = cover
    }

    static func dismantleUIViewController(_ controller: PlayerController, coordinator: ()) {
        controller.stop()
    }

    final class PlayerController: UIViewController, VLCMediaPlayerDelegate {
        let cover = UIImageView()
        private let video = UIView()
        private let spinner = UIActivityIndicatorView(style: .large)
        private let errorLabel = UILabel()
        private let toggle = UIButton(type: .system)
        private let scrubber = UISlider()
        private let source: Source
        // Nil once stopped: stop() hands the player to a background thread for release.
        private var player: VLCMediaPlayer? = VLCMediaPlayer()
        private var reader: VLCByteReader?
        private var preparation: Task<Void, Never>?
        private var hasStartedPlayback = false
        private let playbackID = UUID()

        init(source: Source, cover: UIImage?) {
            self.source = source
            super.init(nibName: nil, bundle: nil)
            self.cover.image = cover
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            cover.contentMode = .scaleAspectFit
            spinner.color = .white
            errorLabel.textColor = .white
            errorLabel.numberOfLines = 0
            errorLabel.textAlignment = .center
            errorLabel.text = L("This video could not be loaded from your node. Check the connection, or download it and open it in a compatible player.")
            toggle.tintColor = .white
            toggle.addTarget(self, action: #selector(togglePlayback), for: .touchUpInside)
            scrubber.tintColor = .white
            scrubber.isContinuous = false
            scrubber.accessibilityLabel = L("Playback position")
            scrubber.addTarget(self, action: #selector(seek), for: .valueChanged)
            let controls = UIStackView(arrangedSubviews: [toggle, scrubber])
            controls.alignment = .center
            controls.spacing = 12
            controls.backgroundColor = UIColor.black.withAlphaComponent(0.65)
            [video, cover, spinner, errorLabel, controls].forEach {
                $0.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview($0)
            }
            let safe = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([video, cover].flatMap {
                [$0.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 $0.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 $0.topAnchor.constraint(equalTo: view.topAnchor),
                 $0.bottomAnchor.constraint(equalTo: view.bottomAnchor)]
            } + [
                spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                errorLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
                errorLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
                controls.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
                controls.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
                controls.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -20),
                toggle.widthAnchor.constraint(equalToConstant: 44),
                toggle.heightAnchor.constraint(equalToConstant: 44)
            ])
            player?.drawable = video
            player?.delegate = self
            start()
        }

        private func start() {
            guard let player else { return }
            reader?.cancel()
            reader = nil
            player.media = nil
            hasStartedPlayback = false
            errorLabel.isHidden = true
            cover.isHidden = false
            scrubber.value = 0
            spinner.startAnimating()
            refreshControls()
            preparation = Task { [weak self, source] in
                do {
                    let media: VLCMedia
                    switch source {
                    case .file(let url):
                        media = VLCMedia(url: url)
                    case .stream(let size, let prepare):
                        let read = try await prepare()
                        try Task.checkCancellation()
                        let reader = VLCByteReader(size: size, read: read)
                        guard reader.size > 0, let streamMedia = LePanVLCMedia(reader) else {
                            self?.showFailure()
                            return
                        }
                        self?.reader = reader
                        media = streamMedia
                    }
                    guard let self, let player = self.player else { return }
                    try Task.checkCancellation()
                    try? AVAudioSession.sharedInstance().setCategory(.playback)
                    try? AVAudioSession.sharedInstance().setActive(true)
                    player.media = media
                    player.play()
                    MediaPlaybackActivity.shared.setPlaying(true, for: self.playbackID)
                } catch is CancellationError {
                } catch {
                    self?.showFailure()
                }
            }
        }

        func stop() {
            MediaPlaybackActivity.shared.setPlaying(false, for: playbackID)
            preparation?.cancel()
            reader?.cancel()
            reader = nil
            guard let player else { return }
            self.player = nil
            player.delegate = nil
            player.stop()
            player.media = nil
            player.drawable = nil
            // The last release destroys libVLC's player, which waits for the thread
            // closing its input, and a stalled input never closes: on the main thread
            // that froze the app (cPhone17, 2026-12-03). Release it on a background
            // thread, as Android does. VLCKit's event blocks queued on main during
            // stop also hold the player, so let them run first.
            DispatchQueue.global(qos: .utility).async { [player] in
                DispatchQueue.main.sync {}
                withExtendedLifetime(player) {}
            }
        }

        nonisolated func mediaPlayerStateChanged(_ notification: Notification) {
            Task { @MainActor [weak self] in self?.refreshPlayback() }
        }

        nonisolated func mediaPlayerTimeChanged(_ notification: Notification) {
            Task { @MainActor [weak self] in self?.refreshPlayback() }
        }

        private func refreshPlayback() {
            guard let player, player.media != nil else { return }
            let state = player.state
            MediaPlaybackActivity.shared.setPlaying(state == .playing || state == .buffering || state == .opening, for: playbackID)
            if state == .error {
                showFailure()
                return
            }
            // VLCKit can report a buffering event after the playback clock
            // has started. Keep the startup spinner dismissed for this item.
            if state == .playing || (player.time.value?.int64Value ?? 0) > 0 {
                hasStartedPlayback = true
            }
            if hasStartedPlayback || state == .paused || state == .ended || state == .stopped {
                spinner.stopAnimating()
            }
            if hasStartedPlayback && player.hasVideoOut {
                cover.isHidden = true
            }
            refreshControls()
        }

        private func showFailure() {
            MediaPlaybackActivity.shared.setPlaying(false, for: playbackID)
            spinner.stopAnimating()
            errorLabel.isHidden = false
            refreshControls()
        }

        private func refreshControls() {
            guard let player else { return }
            let playing = player.isPlaying
            toggle.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill"), for: .normal)
            toggle.accessibilityLabel = L(playing ? "Pause" : "Play")
            toggle.isEnabled = !errorLabel.isHidden || (player.media != nil && (player.canPause || player.state == .ended || player.state == .paused))
            scrubber.isEnabled = player.isSeekable && errorLabel.isHidden && player.state != .ended
            if !scrubber.isTracking, player.position.isFinite {
                scrubber.value = player.position
            }
        }

        @objc private func togglePlayback() {
            guard let player else { return }
            if !errorLabel.isHidden || player.state == .ended {
                reader?.cancel()
                player.stop()
                start()
            } else if player.isPlaying {
                player.pause()
                MediaPlaybackActivity.shared.setPlaying(false, for: playbackID)
            } else {
                player.play()
                MediaPlaybackActivity.shared.setPlaying(true, for: playbackID)
            }
        }

        @objc private func seek() {
            guard let player, player.isSeekable else { return }
            player.position = scrubber.value
        }
    }
}
