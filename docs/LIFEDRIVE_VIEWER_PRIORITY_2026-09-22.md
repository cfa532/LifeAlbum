# Native fullscreen controls and preload priority — September 22, 2026

Installed Android **0.1.10 (12)** on **mate30** and iOS **0.7.25 (37)** on
**cPhone**, replacing Android 0.1.9 (11) and iOS build 36 in place.

Both native fullscreen viewers now omit previous/next buttons. Swiping still
changes items. The exit button appears on opening, navigation, or a tap and
hides after two seconds. Tap observation leaves photo zoom, video controls,
long-press actions, and swipe dismissal with their existing handlers.

Android's prior preloads belonged to the outgoing page's loading effect.
Swiping cancelled that effect and could discard the partial download of the
newly selected file. The second preload also waited for the first entire file,
and background backups had no explicit yielding mechanism. These are findings
from code review; background contention was not measured on the device.

Android now owns preloads at gallery scope. It starts two independent jobs
after the current photo is decoded or the video player is prepared. A preload
survives selection of that file, and the photo loader shares the existing
per-file lock. Work outside the current item and its next two media files is
cancelled; closing or backgrounding the viewer cancels speculative jobs.
File-list thumbnail and text-preview requests are suspended behind the viewer.

Automatic backups finish an already-started request, then yield while viewer
loads, preloads, or video range reads are pending. They resume automatically
when those reads finish or are cancelled, without changing backup preferences
or receipts. Yielding happens before signing each backup request, so waiting
does not age its authentication timestamp. Existing backup checkpoints and
bounded-pass continuation remain in use.

Release builds, Android release lint, signature/version checks, APK alignment,
and whitespace checks passed. Device inventory confirms the versions above;
Android remains non-debuggable. Existing local development signing identities
were retained. Neither app was uninstalled, and no app data was cleared.

No tests were run. Gesture behavior and perceived preload speed during active
backup remain for user verification. This update changes the native viewers;
it does not deploy the web app.
