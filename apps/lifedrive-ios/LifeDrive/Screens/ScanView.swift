import AVFoundation
import SwiftUI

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
                ProgressView(L("Sending the pass…"))
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else if let failure {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.orange)
                    Text(L("That scan did not go through")).font(.title3.weight(.semibold))
                    Text(failure)
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(L("Try again")) {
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
                    Text(L("Point this at the code on the LifeDrive sign-in page."))
                        .font(.footnote)
                        .padding(10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 28)
                }
            }
        }
        .navigationTitle(L("Scan to sign in"))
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
                Text(L("On your computer, open"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                if household != nil {
                    Picker(L("Address"), selection: $useHousehold) {
                        Text(L("Public")).tag(false)
                        Text(L("Local network")).tag(true)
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
                        Label(copied ? L("Copied") : L("Copy link"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                    ShareLink(item: link) {
                        Label(L("Send"), systemImage: "square.and.arrow.up").font(.footnote)
                    }
                    .buttonStyle(.bordered)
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
                model.showToast(L("Sent to that browser — it should sign in right away."))
                dismiss()
            case .failed(let message):
                failure = message
            }
        }
    }
}
