package uk.inoku.lifedrive.core

import android.content.Context

/**
 * The per-app chat-backup user guide, dropped into a drive's Files when that
 * backup is turned on: English always, plus the phone's language when the app is
 * translated into it. The same texts ship in the iOS app (LifeDrive/Guide); keep
 * them identical.
 */
object ChatGuide {
    private val editions = mapOf(
        "WeChat" to mapOf("en" to "WeChat Backup Guide.md", "zh-Hans" to "微信备份使用指南.md",
            "zh-Hant" to "微信備份使用說明.md", "ja" to "WeChat バックアップガイド.md"),
        "LINE" to mapOf("en" to "LINE Backup Guide.md", "zh-Hans" to "LINE 备份使用指南.md",
            "zh-Hant" to "LINE 備份使用說明.md", "ja" to "LINE バックアップガイド.md"),
    )
    private val resourcePrefix = mapOf("WeChat" to "wechat-guide", "LINE" to "line-guide")

    /** Every language edition's filename for one app. */
    fun names(app: String): Set<String> = editions[app]?.values?.toSet().orEmpty()

    fun files(context: Context, app: String): List<WelcomeGuide.Guide> {
        val map = editions[app] ?: return emptyList()
        val prefix = resourcePrefix[app] ?: return emptyList()
        val language = Localization.language()
        return (if (language != "en" && language in map) listOf("en", language) else listOf("en")).map {
            WelcomeGuide.Guide(map.getValue(it), context.assets.open("guide/$prefix-$it.md").use { input -> input.readBytes() })
        }
    }
}
