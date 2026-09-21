# LeDrive / 乐盘 brand assets

Selected by the user on 2026-09-21. Both concept boards are retained unchanged.

| Asset | Decision |
| --- | --- |
| [Held Memory concept](held-memory-concept.png) | Selected for current use. |
| [Happy Archive concept](happy-archive-concept.png) | Approved alternative; retained for future use. |
| [Held Memory master](held-memory-master.png) | Standalone opaque square raster artwork derived from the selected concept. |

## Naming

- China-market domain: **LePan.org**.
- International domain: **LeDrive.org**.
- Chinese consumer name: **乐盘**, exactly this spelling for both Simplified and Traditional Chinese.
- Consumer name for other languages: **LeDrive**.
- Underlying project/service: **LifeDrive**. Existing package names, application IDs, deep links, storage identifiers, and user paths are not renamed by this icon change.

The same symbol represents both consumer names. Web, iOS, and Android now include [interface translations and localized app names](../../../apps/localization/README.md) for English, Simplified Chinese, Traditional Chinese, and Japanese. Domain configuration remains separate work.

## Current application assets

- iOS: `apps/lifedrive-ios/LifeDrive/Assets.xcassets/AppIcon.appiconset/icon-1024.png` — 1024 × 1024, opaque.
- Android launcher: `apps/lifedrive-android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png` — 192 × 192, opaque.
- Web: `apps/inoku-web-demo/src/assets/ledrive-icon.png` — 128 × 128, used for the login/sidebar mark and browser favicon. Embedded by Vite to support both domain and direct Leither entry routes.

The native launcher background fills the square so platform masks control its corners. Android's separate notification/provider drawable remains a functional file icon; it is not the launcher asset. These changes do not publish a release or install an update on a device.

The 1254 × 1254 master is the retained source for these raster exports. Exports were proportionally resized with macOS `sips`; the artwork was generated with the built-in image-generation tool, not the CLI fallback. Do not regenerate the logo when exporting additional sizes, and do not treat the size labels on concept boards as verified pixel measurements. A vector master has not yet been created.

## Standalone artwork prompt

Reference: `held-memory-concept.png` (the first displayed design).

> Extract and faithfully reproduce the selected Held Memory app icon from the LARGE icon on the LEFT of the provided approved brand board as ONE standalone production app icon. Output exactly 1024x1024 pixels, square opaque RGB image, full-bleed uniform moss green #4D695D background all the way to all four corners. No rounded outer mask: iOS/Android apply their own mask. Preserve the exact approved cream thick organic curved enclosure and single circular terracotta seed, including curve orientation, tapered/asymmetric weight, and proportions. The curved enclosure resembles a gently tilted open embrace with opening upper right; NOT a new design, no redesign, no extra strokes. Center the approved mark optically with about 20 percent safe space on all sides; symbol spans around 60 percent of square. All cream and terracotta shapes solid flat colors (#F5F3ED and #D9684A); clean smooth antialiased boundaries. Remove ALL presentation-board content: no heading, words, Chinese characters, captions, alternate logos, sizes, frame, paper margin, border, shadows, texture, gradients, highlights or transparency. This is the selected brand icon for both LeDrive and 乐盘. Output only the one square app icon.

The generated master was 1254 × 1254 despite the requested dimensions; the iOS export is resized to the required 1024 × 1024. Concept boards and master remain available at their original resolution.
