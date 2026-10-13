import SwiftUI

/// A small Markdown reader for the guide files and for any .md file in the drive.
///
/// Block structure (headings, lists, quotes, code, rules) is read here. Inline
/// styling (bold, italic, code, links) comes from AttributedString's Markdown
/// parser, which also makes links tappable. The Android app has the same block set
/// in MarkdownView.kt; keep them alike.
struct MarkdownDocument: Identifiable {
    let id = UUID()
    let name: String
    let text: String
}

extension DriveObject {
    var isMarkdown: Bool {
        ["md", "markdown"].contains((displayName as NSString).pathExtension.lowercased())
    }
}

struct MarkdownViewer: View {
    let document: MarkdownDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(MarkdownBlock.parse(document.text).enumerated()), id: \.offset) { _, block in
                        block.view
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .textSelection(.enabled)
            }
            .navigationTitle(document.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Done")) { dismiss() } }
            }
        }
    }
}

enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case paragraph(String)
    case item(marker: String, level: Int, text: String)
    case quote(String)
    case code(String)
    case rule

    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        for line in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if trimmed.hasPrefix("```") { blocks.append(.code(code!.joined(separator: "\n"))); code = nil }
                else { code!.append(line) }
                continue
            }
            if trimmed.hasPrefix("```") { flush(); code = []; continue }
            if trimmed.isEmpty { flush(); continue }
            if let heading = headingLine(trimmed) { flush(); blocks.append(heading); continue }
            if trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first), trimmed.allSatisfy({ $0 == first }) {
                flush(); blocks.append(.rule); continue
            }
            let level = line.prefix(while: { $0 == " " }).count / 2
            if let match = trimmed.firstMatch(of: #/^([-*+])\s+(.*)$/#) {
                flush(); blocks.append(.item(marker: "•", level: level, text: String(match.2))); continue
            }
            if let match = trimmed.firstMatch(of: #/^(\d+)[.)]\s+(.*)$/#) {
                flush(); blocks.append(.item(marker: "\(match.1).", level: level, text: String(match.2))); continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                let quoted = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                if case .quote(let before)? = blocks.last {
                    blocks[blocks.count - 1] = .quote(before + " " + quoted)
                } else {
                    blocks.append(.quote(quoted))
                }
                continue
            }
            // An indented line right after a list item continues that item.
            if line.hasPrefix(" "), paragraph.isEmpty, case .item(let marker, let level, let text)? = blocks.last {
                blocks[blocks.count - 1] = .item(marker: marker, level: level, text: text + " " + trimmed)
                continue
            }
            paragraph.append(trimmed)
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    private static func headingLine(_ line: String) -> MarkdownBlock? {
        guard let match = line.firstMatch(of: #/^(#{1,6})\s+(.*)$/#) else { return nil }
        let text = String(match.2).trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        return .heading(match.1.count, text)
    }

    /// Bold, italic, code and links. A bare web address becomes a link too.
    static func inline(_ text: String) -> AttributedString {
        // Wrap bare addresses as <url>, leaving ones already inside (url), <url> or [text](url).
        let linked = text.replacing(#/(^|[^(<\[])(https?://[^\s)>\]]+)/#) { "\($0.1)<\($0.2)>" }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: linked, options: options)) ?? AttributedString(text)
    }

    @ViewBuilder var view: some View {
        switch self {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(level == 1 ? .title.bold() : level == 2 ? .title2.bold() : .title3.bold())
                .padding(.top, level <= 2 ? 8 : 0)
        case .paragraph(let text):
            Text(Self.inline(text))
        case .item(let marker, let level, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).frame(minWidth: 18, alignment: .trailing)
                Text(Self.inline(text))
            }
            .padding(.leading, CGFloat(level) * 18)
        case .quote(let text):
            Text(Self.inline(text))
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Rectangle().fill(.secondary.opacity(0.5)).frame(width: 3) }
        case .code(let text):
            ScrollView(.horizontal) {
                Text(text).font(.system(.callout, design: .monospaced)).padding(12)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        case .rule:
            Divider()
        }
    }
}
