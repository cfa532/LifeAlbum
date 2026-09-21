import SwiftUI

/// Compact alert-style popup with room for the saved content-search checkbox.
struct FileSearchDialog: View {
    @Binding var keywords: String
    @Binding var includeContents: Bool
    var allowsContentSearch = true
    let onSearch: () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var keywordsFocused: Bool

    private var canSearch: Bool {
        !keywords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 0) {
                VStack(spacing: 14) {
                    TextField(L("Keywords"), text: $keywords)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($keywordsFocused)
                        .submitLabel(.search)
                        .onSubmit { if canSearch { submit() } }
                        .accessibilityLabel(L("Search keywords"))
                    if allowsContentSearch {
                        Toggle(L("Search file contents"), isOn: $includeContents)
                            .toggleStyle(SearchCheckboxStyle())
                            .font(.subheadline)
                    } else {
                        Text(L("Search backup filenames"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                Divider()
                HStack(spacing: 0) {
                    Button { dismiss() } label: {
                        Text(L("Cancel")).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    Divider().frame(height: 44)
                    Button(action: submit) {
                        Text(L("Search")).fontWeight(.semibold)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(!canSearch)
                }
                .buttonStyle(.borderless)
            }
            .frame(maxWidth: 290)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(24)
        }
        .onAppear { keywordsFocused = true }
        .presentationBackground(.clear)
    }

    private func submit() {
        onSearch()
        dismiss()
    }
}

private struct SearchCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.title3).foregroundStyle(Color.accentColor)
                configuration.label.foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? L("Checked") : L("Unchecked"))
    }
}
