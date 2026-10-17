import CoreImage.CIFilterBuiltins
import SwiftUI

/// The QR code for a device or user invitation, so the other phone can scan it directly
/// instead of receiving a file. The Android app has the same in InvitationQr.kt.
enum InvitationQR {
    /// The fields the phone's setup reads. The node enforces the expiry, and the full
    /// invitation stays available as a file. The installer prints its QR from the same list.
    private static let fields = [
        "type", "version", "app_id", "node_id", "endpoint", "transport",
        "transport_key", "certificate_sha256", "request_id", "secret",
    ]

    static func payload(_ invitation: [String: Any]) -> String? {
        var subset: [String: Any] = [:]
        for key in fields { if let value = invitation[key] { subset[key] = value } }
        guard let data = try? JSONSerialization.data(withJSONObject: subset, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Modules are scaled by whole pixels so the code stays sharp at any size.
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

struct InvitationQRView: View {
    let payload: String
    let shareFile: () -> Void
    let done: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text(L("Scan this code on the other device")).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                    if let image = InvitationQR.image(payload) {
                        // Dark modules on white whatever the appearance: a scanner needs the contrast
                        // and a quiet zone around the code.
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .padding(20)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: 360)
                            .accessibilityHidden(true)
                    }
                    SettingsInfoHeader(title: L("Pair another device"), message: L("Pair another device with your existing personal drive using this invitation. On that device, open LePan and go to Settings → Set up users → Scan QR code. The code works for ten minutes. Keep it private."))
                    Button(L("Send invitation"), action: shareFile).buttonStyle(.bordered)
                }
                .padding(20)
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("Done"), action: done) } }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
