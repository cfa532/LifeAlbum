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
    @State private var outcome: String?
    @State private var working = false
    /// One scan per visit to this screen. A camera reports the same code many
    /// times a second, and each deposit is a write to the node.
    @State private var handled = false

    var body: some View {
        ZStack {
            CameraScanner { scanned in
                guard !handled else { return }
                handled = true
                working = true
                Task {
                    outcome = await model.depositQRLogin(scanned)
                    working = false
                }
            }
            .ignoresSafeArea(edges: .bottom)

            VStack {
                Spacer()
                if working {
                    ProgressView("Signing that browser in…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else if let outcome {
                    VStack(spacing: 10) {
                        Text(outcome).multilineTextAlignment(.center)
                        Button("Scan another") {
                            self.outcome = nil
                            handled = false
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    Text("Point this at the code on the LifeDrive sign-in page.")
                        .font(.footnote)
                        .padding(10)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            .padding(.bottom, 28)
        }
        .navigationTitle("Scan to sign in")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A plain AVFoundation QR reader.
///
/// The capture session is started and stopped off the main thread because
/// `startRunning` blocks, and the delegate hops back to the main actor before
/// touching SwiftUI state.
struct CameraScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}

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

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let session = session
            guard !session.isRunning else { return }
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let session = session
            guard session.isRunning else { return }
            DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
        }
    }
}
