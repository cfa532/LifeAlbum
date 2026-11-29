import Foundation

/// The per-app chat-backup user guide, dropped into a drive's Files when that
/// backup is turned on: English always, plus the phone's language when the app
/// is translated into it. The same texts ship in the Android app
/// (app/src/main/assets/guide); keep them identical.
enum ChatGuide {
    private static let editions: [String: [String: String]] = [
        "WeChat": [
            "en": "WeChat Backup Guide.md",
            "zh-Hans": "微信备份使用指南.md",
            "zh-Hant": "微信備份使用說明.md",
            "ja": "WeChat バックアップガイド.md",
        ],
        "LINE": [
            "en": "LINE Backup Guide.md",
            "zh-Hans": "LINE 备份使用指南.md",
            "zh-Hant": "LINE 備份使用說明.md",
            "ja": "LINE バックアップガイド.md",
        ],
    ]
    private static let resourcePrefix = ["WeChat": "wechat-guide", "LINE": "line-guide"]

    /// Every language edition's filename for one app, so callers can find a copy
    /// already in Files whatever the phone's language.
    static func names(_ app: String) -> Set<String> { Set((editions[app] ?? [:]).values) }

    static func files(_ app: String) throws -> [WelcomeGuide.File] {
        guard let map = editions[app], let prefix = resourcePrefix[app] else { return [] }
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let selected = language != "en" && map[language] != nil ? ["en", language] : ["en"]
        return try selected.map { language in
            guard let url = Bundle.main.url(forResource: "\(prefix)-\(language)", withExtension: "md") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return WelcomeGuide.File(name: map[language]!, text: try Data(contentsOf: url))
        }
    }
}
