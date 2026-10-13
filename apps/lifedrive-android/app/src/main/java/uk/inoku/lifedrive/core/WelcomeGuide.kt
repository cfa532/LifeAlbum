package uk.inoku.lifedrive.core

import android.content.Context

/**
 * The user guide left in a drive's Files when a device first pairs with it: English
 * always, plus the phone's own language when the app is translated into it.
 *
 * The same four texts ship in the iOS app (LifeDrive/Guide). Keep them identical.
 */
object WelcomeGuide {
    class Guide(val name: String, val text: ByteArray)

    private val english = "guide-en" to "LePan Guide.md"
    private val translated = mapOf(
        "zh-Hans" to ("guide-zh-Hans" to "LePan 使用指南.md"),
        "zh-Hant" to ("guide-zh-Hant" to "LePan 使用說明.md"),
        "ja" to ("guide-ja" to "LePan ガイド.md"),
    )

    fun files(context: Context): List<Guide> =
        listOfNotNull(english, translated[Localization.language()]).map { (resource, name) ->
            Guide(name, context.assets.open("guide/$resource.md").use { it.readBytes() })
        }
}
