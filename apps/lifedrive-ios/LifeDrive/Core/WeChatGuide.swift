import Foundation

/// Either existing language edition suppresses all creation, preserving edits.
enum WeChatGuide {
    private static let editions = [
        "en": "WeChat Backup Guide.md",
        "zh-Hans": "微信备份使用指南.md",
        "zh-Hant": "微信備份使用說明.md",
        "ja": "WeChat バックアップガイド.md",
    ]
    static let names = Set(editions.values)
    static func files() throws -> [WelcomeGuide.File] {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let selected = language != "en" && editions[language] != nil ? ["en", language] : ["en"]
        return try selected.map { language in
            guard let url = Bundle.main.url(forResource: "wechat-guide-" + language, withExtension: "md") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return WelcomeGuide.File(name: editions[language]!, text: try Data(contentsOf: url))
        }
    }
}
