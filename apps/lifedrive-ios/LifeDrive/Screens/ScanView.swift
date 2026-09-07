import AVFoundation
import SwiftUI

/// Signing a browser in by scanning the code it drew.
///
/// The phone is the identity here. It mints a short passport, seals it to the
/// ephemeral key in the code, and leaves it on the node for the browser to
/// collect -- the browser never holds a key, and never needs one.
/// See docs/LIFEDRIVE_QR_LOGIN.md.
struct ScanView: View {
    @EnvironmentObject private var model: AppModel
    @State private var outcome: AppModel.QRLoginOutcome?
    @State private var working = false
    /// One scan per visit to this screen. A camera reports the same code many
    /// times a second, and each deposit is a write to the node.
    @State private var handled = false

    var body: some View {
        ZStack {
            // The camera stops once there is something to report. Leaving the
            // preview running under a result is what made a finished scan look
            // like a scan still in progress.
            CameraScanner(isActive: outcome == nil && !working) { scanned in
                guard !handled else { return }
                handled = true
                working = true
                Task {
                    outcome = await model.depositQRLogin(scanned)
                    working = false
                }
            }
            .ignoresSafeArea(edges: .bottom)

            if working {
                Color.black.opacity(0.45).ignoresSafeArea()
                ProgressView("Sending the pass…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else if let outcome {
                Color.black.opacity(0.55).ignoresSafeArea()
                result(for: outcome)
            } else {
                VStack {
                    Spacer()
                    Text("Point this at the code on the LifeDrive sign-in page.")
                        .font(.footnote)
                        .padding(10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 28)
                }
            }
        }
        .navigationTitle("Scan to sign in")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func result(for outcome: AppModel.QRLoginOutcome) -> some View {
        VStack(spacing: 14) {
            switch outcome {
            case .sent:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(.green)
                Text("Sent to that browser")
                    .font(.title3.weight(.semibold))
                // The phone cannot watch the browser sign in -- all it did was
                // leave a sealed pass on the node, and the browser collects it.
                // So this says what this phone actually did.
                Text("It should sign in right away. You can put the phone down.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.orange)
                Text("That scan did not go through")
                    .font(.title3.weight(.semibold))
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Scan another") {
                self.outcome = nil
                handled = false
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 2)
        }
        .padding(26)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 28)
    }
}

/// A plain AVFoundation QR reader.
///
/// The capture session is started and stopped off the main thread because
/// `startRunning` blocks, and the delegate hops back to the main actor before
/// touching SwiftUI state.
struct CameraScanner: UIViewControllerRepresentable {
    let isActive: Bool
    let onScan: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        controller.setRunning(isActive)
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        private let onScan: (String) -> Void

        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput objects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard let code = objects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first,
                  let value = code.stringValue else { return }
            let scan = onScan
            Task { @MainActor in scan(value) }
        }
    }

    final class ScannerController: UIViewController {
        weak var delegate: AVCaptureMetadataOutputObjectsDelegate?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(delegate, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
        }

        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            preview?.frame = view.bounds
        }

        /// startRunning and stopRunning both block, so neither may be called on
        /// the main actor.
        func setRunning(_ running: Bool) {
            let session = session
            guard running != session.isRunning else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                if running { session.startRunning() } else { session.stopRunning() }
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            setRunning(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            setRunning(false)
        }
    }
}
