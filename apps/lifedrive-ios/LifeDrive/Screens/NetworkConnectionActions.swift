import SwiftUI

@MainActor
final class NetworkConnectionActions: ObservableObject {
    @Published var renaming: NetworkDrive?
    @Published var removing: NetworkDrive?
    @Published var alias = ""
    @Published var working = false
    @Published var failure = ""
    var validAlias: Bool {
        let value = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.utf8.count <= 240 && !value.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" })
    }
    func rename(_ drive: NetworkDrive) { guard !working else { return }; failure = ""; alias = drive.name; renaming = drive }
    func remove(_ drive: NetworkDrive) { guard !working else { return }; failure = ""; removing = drive }
    func reset() { renaming = nil; removing = nil; failure = ""; alias = "" }
    func apply(_ op: String, drive: NetworkDrive, model: AppModel, changed: (NetworkDrive, NetworkDrive?) -> Void) async {
        guard !working, let client = model.client, let scope = model.identity?.cacheIdentity else { return }
        working = true; failure = ""
        defer { working = false }
        let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result = try await client.householdCall(op, ["id": drive.id, "name": name])
            try Task.checkCancellation()
            guard model.identity?.cacheIdentity == scope else { return }
            if op == "network.rename" {
                let updated = NetworkDrive(.map(result))
                guard updated.id == drive.id else { throw HouseholdError(L("The node refused this request.")) }
                await NetworkListingCache.shared.updateDrive(drive, to: updated, scope: scope)
                guard model.identity?.cacheIdentity == scope else { return }
                changed(drive, updated)
            } else {
                guard result["removed"]?.boolValue == true else { throw HouseholdError(L("The node refused this request.")) }
                await NetworkListingCache.shared.updateDrive(drive, to: nil, scope: scope)
                guard model.identity?.cacheIdentity == scope else { return }
                changed(drive, nil)
            }
            reset()
        } catch is CancellationError {} catch {
            guard model.identity?.cacheIdentity == scope else { return }
            failure = L(error.localizedDescription)
        }
    }
}

struct NetworkConnectionDialogs: ViewModifier {
    @ObservedObject var actions: NetworkConnectionActions
    @EnvironmentObject private var model: AppModel
    let changed: (NetworkDrive, NetworkDrive?) -> Void
    func body(content: Content) -> some View {
        content
            .disabled(actions.working)
            .overlay {
                if actions.working && actions.renaming == nil {
                    ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .sheet(item: $actions.renaming) { drive in
                NavigationStack {
                    Form {
                        Section {
                            LabeledContent(L("Alias")) { TextField(L("Alias"), text: $actions.alias).multilineTextAlignment(.trailing) }
                        } footer: { Text(L("Changes only the name shown in Files.")) }
                        if !actions.failure.isEmpty { Text(actions.failure).foregroundStyle(.red) }
                        if actions.working { ProgressView() }
                    }
                    .disabled(actions.working)
                    .navigationTitle(L("Rename connection"))
                    .navigationBarTitleDisplayMode(.inline)
                    .interactiveDismissDisabled(actions.working)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { actions.reset() }.disabled(actions.working) }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L("Save")) { Task { await actions.apply("network.rename", drive: drive, model: model, changed: changed) } }
                                .disabled(actions.working || !actions.validAlias)
                        }
                    }
                }
            }
            .confirmationDialog(L("Delete connection?"), isPresented: Binding(get: { actions.removing != nil }, set: { if !$0 { actions.removing = nil } }), titleVisibility: .visible, presenting: actions.removing) { drive in
                Button(L("Delete Connection"), role: .destructive) {
                    Task { await actions.apply("network.remove", drive: drive, model: model, changed: changed) }
                }
                Button(L("Cancel"), role: .cancel) { actions.removing = nil }
            } message: { drive in
                Text(drive.name + "\n" + L("The files on the original share will remain unchanged."))
            }
            .alert(L("Network drive connection"), isPresented: Binding(get: { !actions.failure.isEmpty && actions.renaming == nil }, set: { if !$0 { actions.failure = "" } })) {
                Button(L("OK"), role: .cancel) { actions.failure = "" }
            } message: { Text(actions.failure) }
            .onChange(of: model.identity?.cacheIdentity) { _, _ in actions.reset() }
    }
}
