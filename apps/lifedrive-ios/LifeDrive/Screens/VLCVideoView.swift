#if DEBUG && canImport(MobileVLCKit)
import AVFoundation
import MobileVLCKit
import SwiftUI

extension VLCByteReader: LePanVLCInput {}

struct VLCVideoView: UIViewControllerRepresentable {
    let size: Int64
    let cover: UIImage?
    let prepare: @MainActor () async throws -> VLCByteReader.ReadRange

    static func supports(_ name: String) -> Bool {
        ["mkv", "webm", "avi", "wmv"].contains((name as NSString).pathExtension.lowercased())
    }

    func makeUIViewController(context: Context) -> PlayerController {
        PlayerController(size: size, cover: cover, prepare: prepare)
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
        private let size: Int64
        private let prepare: @MainActor () async throws -> VLCByteReader.ReadRange
        private let player = VLCMediaPlayer()
        private var reader: VLCByteReader?
        private var preparation: Task<Void, Never>?
        private var hasStartedPlayback = false

        init(size: Int64, cover: UIImage?, prepare: @escaping @MainActor () async throws -> VLCByteReader.ReadRange) {
            self.size = size
            self.prepare = prepare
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
            player.drawable = video
            player.delegate = self
            start()
        }

        private func start() {
            reader?.cancel()
            reader = nil
            player.media = nil
            hasStartedPlayback = false
            errorLabel.isHidden = true
            cover.isHidden = false
            scrubber.value = 0
            spinner.startAnimating()
            refreshControls()
            preparation = Task { [weak self, prepare, size] in
                do {
                    let read = try await prepare()
                    try Task.checkCancellation()
                    guard let self else { return }
                    let reader = VLCByteReader(size: size, read: read)
                    guard reader.size > 0, let media = LePanVLCMedia(reader) else {
                        showFailure()
                        return
                    }
                    try? AVAudioSession.sharedInstance().setCategory(.playback)
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self.reader = reader
                    player.media = media
                    player.play()
                } catch is CancellationError {
                } catch {
                    self?.showFailure()
                }
            }
        }

        func stop() {
            preparation?.cancel()
            reader?.cancel()
            player.delegate = nil
            player.stop()
            player.media = nil
            player.drawable = nil
            reader = nil
        }

        nonisolated func mediaPlayerStateChanged(_ notification: Notification) {
            Task { @MainActor [weak self] in self?.refreshPlayback() }
        }

        nonisolated func mediaPlayerTimeChanged(_ notification: Notification) {
            Task { @MainActor [weak self] in self?.refreshPlayback() }
        }

        private func refreshPlayback() {
            guard reader != nil else { return }
            let state = player.state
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
            spinner.stopAnimating()
            errorLabel.isHidden = false
            refreshControls()
        }

        private func refreshControls() {
            let playing = player.isPlaying
            toggle.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill"), for: .normal)
            toggle.accessibilityLabel = L(playing ? "Pause" : "Play")
            toggle.isEnabled = !errorLabel.isHidden || (reader != nil && (player.canPause || player.state == .ended || player.state == .paused))
            scrubber.isEnabled = player.isSeekable && errorLabel.isHidden && player.state != .ended
            if !scrubber.isTracking, player.position.isFinite {
                scrubber.value = player.position
            }
        }

        @objc private func togglePlayback() {
            if !errorLabel.isHidden || player.state == .ended {
                reader?.cancel()
                player.stop()
                start()
            } else if player.isPlaying {
                player.pause()
            } else {
                player.play()
            }
        }

        @objc private func seek() {
            guard player.isSeekable else { return }
            player.position = scrubber.value
        }
    }
}
#endif
