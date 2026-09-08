import AVFoundation
import SwiftUI
import VisionKit

/// Signing a browser in by scanning the code it drew.
///
/// The phone is the identity here. It mints a short passport, seals it to the
/// ephemeral key in the code, and leaves it on the node for the browser to
/// collect -- the browser never holds a key, and never needs one.
/// See docs/LIFEDRIVE_QR_LOGIN.md.
///
/// Scanning is done once or twice in the life of the app, so it lives in the
/// files menu rather than in the tab bar.
struct ScanView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var failure: String?
    @State private var working = false
    @State private var copied = false
    /// The node's own address, when this phone reached it on the household
    /// network. Nothing is offered when there is none: away from home the
    /// public name is the only address that works, and a choice between one
    /// thing is not a choice.
    @State private var household: URL?
    @State private var useHousehold = false
    /// One scan per visit. A camera reports the same code many times a second
    /// and each deposit is a write to the node.
    @State private var handled = false

    var body: some View {
        ZStack {
            CodeScanner(isActive: !handled, onScan: deposit)
                .ignoresSafeArea(edges: .bottom)

            if working {
                Color.black.opacity(0.45).ignoresSafeArea()
                ProgressView("Sending the pass…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else if let failure {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.orange)
                    Text("That scan did not go through").font(.title3.weight(.semibold))
                    Text(failure)
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try again") {
                        self.failure = nil
                        handled = false
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(26)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 28)
            } else {
                VStack {
                    address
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

    /// Where to open LifeDrive on the computer whose code is about to be
    /// scanned.
    ///
    /// There is nothing to scan until a browser is showing a sign-in page, and
    /// nothing on the computer says where to find one. The address carries this
    /// household's node id, so the page knows whose drive to open before anyone
    /// has scanned anything -- see LifeDrive.webClientURL.
    private var link: URL? {
        if useHousehold, let household { return LifeDrive.nodeClientURL(at: household) }
        return LifeDrive.webClientURL(forNode: model.identity?.nodeID ?? "")
    }

    @ViewBuilder
    private var address: some View {
        if let link {
            VStack(alignment: .leading, spacing: 8) {
                Text("On your computer, open")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                if household != nil {
                    Picker("Address", selection: $useHousehold) {
                        Text("Anywhere").tag(false)
                        Text("This network").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: useHousehold) { _, _ in copied = false }
                }
                Text(link.absoluteString)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = link.absoluteString
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy link",
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                    ShareLink(item: link) {
                        Label("Send", systemImage: "square.and.arrow.up").font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
                if useHousehold {
                    Text("Works only on this network, and is far quicker: the browser reaches your node directly instead of out through the router and back.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .task {
                // Only when this phone actually reached the node that way. The
                // address is the one it is using, so if it is on the household
                // network the browser beside it can be too.
                if let node = await model.nodeAddress(), LifeDrive.isHouseholdAddress(node) {
                    household = node
                }
            }
        }
    }

    private func deposit(_ scanned: String) {
        guard !handled else { return }
        handled = true
        working = true
        Task {
            let outcome = await model.depositQRLogin(scanned)
            working = false
            switch outcome {
            case .sent:
                // Nothing left to do here, so the screen leaves rather than
                // asking to be dismissed. The confirmation follows it out.
                model.showToast("Sent to that browser — it should sign in right away.")
                dismiss()
            case .failed(let message):
                failure = message
            }
        }
    }
}

/// A QR reader, on VisionKit where that is available.
///
/// The first version of this was AVCaptureMetadataOutput with its delegate on
/// the main queue, no focus configuration and no region of interest, and it felt
/// exactly as slow as that implies. VisionKit's DataScannerViewController is the
/// same machinery Live Text uses: it handles focus, zoom, guidance and
/// highlighting, and it locks onto a code on a screen far faster than a
/// hand-configured capture session does.
///
/// It is not what WeChat does. WeChat's engine is open source as OpenCV's
/// `wechat_qrcode`, and it is a CNN detector plus a super-resolution pass that
/// upscales small or blurry codes before decoding, which is why it reads codes
/// across a room. Matching that means carrying OpenCV and two models; VisionKit
/// closes most of the gap for a code on a screen at arm's length, at no
/// dependency cost. The AVFoundation path below stays for devices VisionKit
/// will not run on, tuned the way it always should have been.
struct CodeScanner: View {
    let isActive: Bool
    let onScan: (String) -> Void

    var body: some View {
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            VisionScanner(isActive: isActive, onScan: onScan)
        } else {
            CaptureScanner(isActive: isActive, onScan: onScan)
        }
    }
}

private struct VisionScanner: UIViewControllerRepresentable {
    let isActive: Bool
    let onScan: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: true,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if isActive {
            try? scanner.startScanning()
        } else {
            scanner.stopScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void

        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            report(items)
        }

        // A code already on screen when scanning starts arrives here rather
        // than in didAdd, so both are handled or the first one can be missed.
        func dataScanner(_ scanner: DataScannerViewController, didUpdate items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            report(items)
        }

        private func report(_ items: [RecognizedItem]) {
            for item in items {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    onScan(value)
                    return
                }
            }
        }
    }
}

/// The fallback, for devices VisionKit's scanner does not support.
private struct CaptureScanner: UIViewControllerRepresentable {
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
        // Detection runs here, not on the main queue. Sharing a queue with the
        // interface is what made the first version feel unresponsive.
        private let detectionQueue = DispatchQueue(label: "uk.inoku.lifedrive.scan")
        private var preview: AVCaptureVideoPreviewLayer?
        private let output = AVCaptureMetadataOutput()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.beginConfiguration()
            session.sessionPreset = .hd1920x1080
            session.addInput(input)
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(delegate, queue: detectionQueue)
                output.metadataObjectTypes = [.qr]
            }
            session.commitConfiguration()
            // A code held at reading distance is close, and the default focus
            // range hunts across the whole span looking for it.
            if let _ = try? device.lockForConfiguration() {
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isAutoFocusRangeRestrictionSupported {
                    device.autoFocusRangeRestriction = .near
                }
                device.unlockForConfiguration()
            }
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
        }

        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            preview?.frame = view.bounds
            // Only the middle of the frame is searched. Scanning the whole
            // image costs work on a region the person is not aiming with.
            if let preview {
                let side = min(view.bounds.width, view.bounds.height) * 0.7
                let box = CGRect(x: view.bounds.midX - side / 2, y: view.bounds.midY - side / 2,
                                 width: side, height: side)
                output.rectOfInterest = preview.metadataOutputRectConverted(fromLayerRect: box)
            }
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
