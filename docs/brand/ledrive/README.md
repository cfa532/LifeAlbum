# LeDrive / 乐盘 brand assets

Selected by the user on 2026-09-21. Both concept boards are retained unchanged.

| Asset | Decision |
| --- | --- |
| [Held Memory concept](held-memory-concept.png) | Selected for current use. |
| [Happy Archive concept](happy-archive-concept.png) | Approved alternative; retained for future use. |
| [Held Memory master](held-memory-master.png) | Standalone opaque square raster artwork refined from the selected concept for launcher-size legibility. |

## Naming

- China-market domain: **LePan.org**.
- International domain: **LeDrive.org**.
- Chinese consumer name: **乐盘**, exactly this spelling for both Simplified and Traditional Chinese.
- Consumer name for other languages: **LeDrive**.
- Underlying project/service: **LifeDrive**. Existing package names, application IDs, deep links, storage identifiers, and user paths are not renamed by this icon change.

The same symbol represents both consumer names. Web, iOS, and Android now include [interface translations and localized app names](../../../apps/localization/README.md) for English, Simplified Chinese, Traditional Chinese, and Japanese. Domain configuration remains separate work.

## Current application assets

- iOS: `apps/lifedrive-ios/LifeDrive/Assets.xcassets/AppIcon.appiconset/icon-1024.png` — 1024 × 1024, opaque.
- Android launcher: density-specific `mipmap-*/ic_launcher.png` legacy fallbacks plus `mipmap-anydpi-v26/ic_launcher.xml` and `ic_launcher_round.xml` adaptive icons. The adaptive foreground is exported separately at each Android density.
- Web: `apps/inoku-web-demo/src/assets/ledrive-icon.png` — 128 × 128, used for the login/sidebar mark and browser favicon. Embedded by Vite to support both domain and direct Leither entry routes.

The native launcher background fills the square so platform masks control its corners. Android uses a solid moss background and a safe-area foreground layer, preventing launchers from shrinking the artwork into a white legacy compatibility disc. Its separate notification/provider drawable remains a functional file icon; it is not the launcher asset. These changes do not publish a release or install an update on a device.

Android 0.1.19 (21) adds a shared 10% foreground inset on each side for both
adaptive launcher variants. Pixel's circular viewport made the previous mark
look oversized and crowded against its edge. The drawable inset scales the
existing artwork uniformly to 80%, preserving its proportions and leaving room
inside the circular safe zone. The raster masters, iOS icon and legacy Android
fallbacks remain unchanged. See [Android adaptive icon sizing](https://developer.android.com/develop/ui/compose/system/icon_design_adaptive).

The 1254 × 1254 master is the retained source for these raster exports. The mark was enlarged and simplified on 2026-09-26 for stronger small-size recognition while preserving the selected Held Memory identity. Exports were proportionally resized with macOS `sips`; Android adaptive foregrounds add platform-safe padding before density resizing. The artwork was refined with the built-in image-generation tool, not the CLI fallback. Do not regenerate the logo when exporting additional sizes, and do not treat the size labels on concept boards as verified pixel measurements. A vector master has not yet been created.

## Standalone artwork prompt

Reference: `held-memory-concept.png` (the first displayed design).

> Extract and faithfully reproduce the selected Held Memory app icon from the LARGE icon on the LEFT of the provided approved brand board as ONE standalone production app icon. Output exactly 1024x1024 pixels, square opaque RGB image, full-bleed uniform moss green #4D695D background all the way to all four corners. No rounded outer mask: iOS/Android apply their own mask. Preserve the approved cream thick organic curved enclosure and single circular terracotta seed, including curve orientation, tapered/asymmetric weight, and proportions. The curved enclosure resembles a gently tilted open embrace with opening upper right; NOT a new design, no extra strokes. Center the mark optically with safe space on all sides; the native iOS/legacy artwork spans around 68 percent of the square, while the Android adaptive foreground is reduced to the platform safe zone during export. All cream and terracotta shapes use #F5F3ED and #D9684A with clean smooth antialiased boundaries. Remove ALL presentation-board content: no heading, words, Chinese characters, captions, alternate logos, sizes, frame, paper margin, border, shadows, texture, gradients, highlights or transparency. This is the selected brand icon for both LeDrive and 乐盘. Output only the one square app icon.

The generated master was 1254 × 1254 despite the requested dimensions; the iOS export is resized to the required 1024 × 1024. Concept boards and master remain available at their original resolution.
