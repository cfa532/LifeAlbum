import SwiftUI

/// Deciding what an anonymous sender delivered.
///
/// An upload link is the one way into the drive for somebody with no device key.
/// A file sent over one lands in a holding area rather than in the owner's
/// folders, and this is where it is kept or discarded. See `pending_entries.go`.
struct InboxView: View {
    @EnvironmentObject private var model: AppModel
    @State private var choosingFolderFor: PendingDelivery?
    @State private var destination = "/"
    @State private var discarding: PendingDelivery?

    var body: some View {
        List {
            ForEach(model.pending) { delivery in
                VStack(alignment: .leading, spacing: 6) {
                    Text(delivery.displayName).font(.callout.weight(.medium)).lineLimit(2)
                    Text(caption(for: delivery))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Keep") {
                            if delivery.destination.isEmpty {
                                // The link that admitted it is gone, so nothing
                                // records where it should go. Ask rather than guess.
                                choosingFolderFor = delivery
                                destination = "/"
                            } else {
                                Task { await model.acceptDelivery(delivery) }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("Discard", role: .destructive) { discarding = delivery }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Spacer()
                    }
                }
                .padding(.vertical, 4)
            }

            if model.pending.isEmpty {
                ContentUnavailableView("Nothing waiting", systemImage: "tray",
                                       description: Text("Files sent over your upload links appear here before they reach your drive."))
            }
        }
        .navigationTitle("Waiting for you")
        .refreshable { await model.refresh() }
        .confirmationDialog("Discard this file?",
                            isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                            titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                if let delivery = discarding { Task { await model.rejectDelivery(delivery) } }
                discarding = nil
            }
            Button("Cancel", role: .cancel) { discarding = nil }
        } message: {
            Text("It is deleted rather than moved to the trash.")
        }
        .sheet(item: $choosingFolderFor) { delivery in
            NavigationStack {
                Form {
                    Section {
                        Picker("Folder", selection: $destination) {
                            Text("Drive root").tag("/")
                            ForEach(model.objects.filter(\.isFolder)) { folder in
                                Text(folder.path).tag(folder.path)
                            }
                        }
                    } footer: {
                        Text("The link that accepted this file no longer exists, so LifeDrive does not know where it was meant to go.")
                    }
                }
                .navigationTitle("Where should it go?")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosingFolderFor = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Keep") {
                            let target = destination
                            Task { await model.acceptDelivery(delivery, destination: target) }
                            choosingFolderFor = nil
                        }
                    }
                }
            }
        }
    }

    private func caption(for delivery: PendingDelivery) -> String {
        let size = ByteCountFormatter.string(fromByteCount: delivery.size, countStyle: .file)
        return delivery.destination.isEmpty
            ? "\(size) · the link that sent it is gone"
            : "\(size) · for \(delivery.destination)"
    }
}
