import SwiftUI
import UIKit

/// The profile's immutable avatar CID changes when the user chooses a new photo.
struct ProfileAvatarView: View {
    @EnvironmentObject private var model: AppModel
    @State private var image: UIImage?
    private var name: String { model.profile?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    private var requestID: String { (model.identity?.cacheIdentity ?? "") + ":" + (model.profile?.avatarCID ?? "") }
    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.14))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let initial = name.first {
                Text(String(initial).uppercased()).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.accentColor)
            } else {
                Image(systemName: "person.fill").font(.system(size: 16)).foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name.isEmpty ? L("Profile") : name)
        .task(id: requestID) {
            image = nil
            let expected = requestID
            guard let cid = model.profile?.avatarCID, DriveClient.validSharedCID(cid),
                  let client = model.client, let origin = await client.nodeURL() else { return }
            do {
                let (data, response) = try await URLSession.shared.data(from: origin.appendingPathComponent("ipfs").appendingPathComponent(cid))
                guard !Task.isCancelled, expected == requestID,
                      (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_500_000 else { return }
                image = UIImage(data: data)
            } catch { /* Keep initials visible when the node or photo is unavailable. */ }
        }
    }
}
