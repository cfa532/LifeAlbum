package uk.inoku.lifedrive.core

import android.content.Context

object WeChatGuide {
    private val editions = mapOf("en" to "WeChat Backup Guide.md", "zh-Hans" to "微信备份使用指南.md",
        "zh-Hant" to "微信備份使用說明.md", "ja" to "WeChat バックアップガイド.md")
    val names = editions.values.toSet()
    fun files(context: Context): List<WelcomeGuide.Guide> {
        val language = Localization.language()
        return (if (language != "en" && language in editions) listOf("en", language) else listOf("en")).map {
            WelcomeGuide.Guide(editions.getValue(it), context.assets.open("guide/wechat-guide-$it.md").use { input -> input.readBytes() })
        }
    }
}
