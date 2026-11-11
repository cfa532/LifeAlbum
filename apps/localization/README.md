# LePan / 乐盘 / 樂盤 localization

The iOS and Android apps use LePan; the web app uses LeDrive in English and Japanese. All three clients support these languages:

| Language | Locale | Consumer name |
| --- | --- | --- |
| English (default and fallback) | `en` | LePan |
| Simplified Chinese | `zh-Hans` | 乐盘 |
| Traditional Chinese | `zh-Hant` | 樂盤 |
| Japanese | `ja` | LePan |

The Traditional Chinese interface uses **樂盤**, including the app name and system permission prompts. Simplified Chinese uses **乐盘**; English and Japanese native apps use **LePan**. The exporter applies the web app’s existing **LeDrive** name to its English and Japanese catalog values; lookup keys remain identical.

## Choosing a language

The web client follows the browser's supported language preferences on first use. Its language selector is available before pairing and in the sidebar, and remembers the choice on that browser. Changing languages reloads the page; the selector is disabled during active file transfers. Chinese script subtags take precedence over region; Taiwan, Hong Kong, and Macau use Traditional Chinese when no script is supplied.

iOS follows the device or per-app language setting. The main app, Share extension, Files extension, and photo-backup extension include localized resources, display names, and applicable permission prompts. The photo-backup extension ships only its own messages. Android follows device or per-app language preferences, with all four languages declared for Android's app-language settings. Older Android versions follow the device language. Unsupported languages fall back to English.

## Updating translations

Edit `catalog.json`, the shared source for all three clients. Each locale must have the same keys. English message keys are stable lookup identifiers; their displayed English values can differ (for example, the historical `LifeDrive` key displays `LePan`). Use `{0}`, `{1}`, etc. for values inserted into complete messages. Preserve these placeholders; CJK translations may omit placeholders used only for an English plural suffix.

Use **端口转发** for “port forwarding” in Simplified Chinese (`zh-Hans`) and **通訊埠轉發** in Traditional Chinese (`zh-Hant`). Use the same wording in sentences that give forwarding instructions.

From the repository root, export the catalog with:

```sh
python3 apps/localization/sync.py
```

The exporter validates locale coverage, interpolation arguments, and literal translation keys used by all three clients (including Vue accessibility attributes and saved Android backup messages), then writes the web JSON catalogs, Android catalog and app-name resources, and each iOS target's `Localizable.strings` and `InfoPlist.strings`. Commit the catalog and generated files together. Add translations here rather than editing generated iOS strings or web catalogs directly. UI code uses `t(key, ...values)` on web and `L(key, ...values)` in Swift/Kotlin. Translate display labels at presentation boundaries; keep sort values and action dispatch identifiers stable.

User filenames, folder paths, entered names, server identifiers, deep links, and storage keys are data and must not be translated. Raw server diagnostic codes remain available for troubleshooting. Previously saved activity messages retain the language in which they were recorded; new activity uses the current language.

Domain routing, package identifiers, URL schemes, and release versions are unchanged. Localization does not configure LePan.org or LeDrive.org, publish an installer, or install native builds.

## Validation

Run `python3 apps/localization/sync.py --check` to verify source key coverage and generated-file parity without rewriting files. The scanner checks literal keys, not every possible runtime string; review dynamic labels and raw UI text separately. Protocol error codes and external system diagnostics intentionally remain available as received.

For validation, use the static catalog check, the web production build, the iOS Simulator build (including extensions), and Android Kotlin/resource compilation. Do not run tests unless the user asks. Device layout and system integration should also be reviewed in each supported language before a store release.
