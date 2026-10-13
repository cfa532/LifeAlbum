import Foundation

/// The user guide left in a drive's Files when a device first pairs with it:
/// English always, plus the phone's own language when the app is translated into it.
///
/// The same four texts ship in the Android app (assets/guide). Keep them identical.
enum WelcomeGuide {
    struct File {
        let name: String
        let text: Data
    }

    private static let english = ("guide-en", "LePan Guide.md")
    private static let translated: [String: (resource: String, name: String)] = [
        "zh-Hans": ("guide-zh-Hans", "LePan 使用指南.md"),
        "zh-Hant": ("guide-zh-Hant", "LePan 使用說明.md"),
        "ja": ("guide-ja", "LePan ガイド.md"),
    ]

    static func files() throws -> [File] {
        var chosen = [english]
        // Bundle.main.preferredLocalizations is the language the interface is shown in.
        if let language = Bundle.main.preferredLocalizations.first, let entry = translated[language] {
            chosen.append((entry.resource, entry.name))
        }
        return try chosen.map { resource, name in
            guard let url = Bundle.main.url(forResource: resource, withExtension: "md") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return File(name: name, text: try Data(contentsOf: url))
        }
    }
}
