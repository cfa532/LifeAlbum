# iOS cached originals before previews — September 22, 2026

iOS 0.7.25 (38) makes fullscreen photos check the original-file cache before
loading or displaying a thumbnail. Previously, the gallery page loaded its
thumbnail independently, allowing it to appear while an already-cached
original was being decoded. The full image still won once decoding finished,
but the intermediate thumbnail was unnecessary.

Photo pages now own their fallback thumbnail and request it only after a
cache miss. A cached original is decoded directly off the main actor, for
both active pages and mounted neighbors. Selecting a page or finishing its
preload invalidates any old thumbnail fallback before the new cache check.
An already-decoded full image remains visible.

Completed photo/video preloads notify matching mounted pages through the
gallery's page state. This lets the neighboring photo replace its preview
with the full cached image before selection, without starting a download for
an inactive page. The notification is scoped to the gallery and the object's
storage key; the callback holds the paging controller weakly. Video posters
retain their existing playback behavior.

Signed Release compilation, signature verification, app/extension version
checks, and whitespace checks passed. Installed 0.7.25 (38) on cPhone as an
upgrade and confirmed its version in device inventory. No app data was cleared.
No tests or on-device swipe-behavior checks were run.
