# Native media cache release — September 22, 2026

Installed release builds in place on both connected physical devices:

- **mate30:** Android **0.1.9 (11)**, replacing 0.1.8 (10).
- **cPhone (iPhone 13):** iOS **0.7.25 (36)**, replacing build 35, with
  matching Share and Files extensions.

The native fullscreen viewers preload the next two photos/videos in the
displayed sort order once the current photo is decoded or video starts
playing. Preloads reuse the media cache, stop at the end of the list, cancel
when the page loses selection or closes, and fail without interrupting viewing.

Both native Settings pages now have **Cache → Clear cache**, with progress and
success/failure feedback in English, Simplified Chinese, Traditional Chinese,
and Japanese. This removes downloaded originals, partial video data, thumbnail
and text-preview caches. It preserves account credentials, listing metadata,
upload staging, export copies, backup receipts, sync settings, and node files.
New browsing and background activity can create fresh previews afterward.

Android release assembly and release lint succeeded (0 errors, 95 warnings).
The APK is non-debuggable, its signature matches the previously installed app,
and its alignment was verified. It uses the existing local development signing
certificate, not a store distribution certificate. ADB fell back from
unsupported incremental installation to streamed installation and reported
success. Installed package metadata confirms 0.1.9 (11) and the original
first-install timestamp.

The signed iOS Release build and signature verification succeeded. The app and
both embedded extensions report 0.7.25 (36). Installation succeeded with the
existing Apple development identity; device inventory confirms build 36.
Neither app was uninstalled, and no app data was cleared during installation.

No tests were run. On-device preloading and Clear cache behavior remain for
user verification. The web viewer changes are built locally but were not
deployed as part of these native-device installations.
