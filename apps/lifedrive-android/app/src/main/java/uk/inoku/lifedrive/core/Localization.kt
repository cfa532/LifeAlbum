package uk.inoku.lifedrive.core

import android.content.Context
import org.json.JSONObject
import java.util.Locale

/** UI text only. Storage names and wire identifiers must remain unchanged. */
object Localization {
    private lateinit var context: Context
    private var catalogs = JSONObject()
    fun initialize(value: Context) {
        context = value
        catalogs = value.assets.open("translations.json").bufferedReader().use { JSONObject(it.readText()) }
    }
    private fun supported(locale: Locale): String? = when (locale.language) {
        "en" -> "en"
        "ja" -> "ja"
        "zh" -> when {
            locale.script == "Hant" -> "zh-Hant"
            locale.script == "Hans" -> "zh-Hans"
            locale.country in setOf("TW", "HK", "MO") -> "zh-Hant"
            else -> "zh-Hans"
        }
        else -> null
    }
    /** The catalog language the interface is shown in: en, ja, zh-Hans or zh-Hant. */
    fun language(): String {
        val locales = if (::context.isInitialized) context.resources.configuration.locales else null
        return locales?.let { list -> (0 until list.size()).firstNotNullOfOrNull { supported(list[it]) } } ?: "en"
    }
    fun text(key: String, args: Array<out Any?>): String {
        val language = language()
        val text = catalogs.optJSONObject(language)?.optString(key)?.takeIf { it.isNotEmpty() }
            ?: catalogs.optJSONObject("en")?.optString(key)?.takeIf { it.isNotEmpty() } ?: key
        return Regex("\\{(\\d+)\\}").replace(text) { match ->
            args.getOrNull(match.groupValues[1].toInt())?.toString() ?: if (match.groupValues[1].toInt() < args.size) "" else match.value
        }
    }
    /** Older releases saved translated status text. Recover exact messages where possible. */
    fun savedText(value: String): String {
        for (language in catalogs.keys()) {
            val catalog = catalogs.optJSONObject(language) ?: continue
            for (key in catalog.keys()) {
                if (!key.contains(Regex("\\{\\d+\\}")) && catalog.optString(key) == value) return text(key, emptyArray())
            }
        }
        return value
    }
}
fun L(key: String, vararg args: Any?): String = Localization.text(key, args)
