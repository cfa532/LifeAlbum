# Android fullscreen viewer — 2026-09-21

Installed Android release 0.1.2 (version code 4) on mate30 as an in-place
upgrade. Pairing, local files, and sync receipts were retained. The APK uses the
existing device installation's local development certificate; it is a
non-debuggable release build, not a store-signed distribution.

## Changes

- Black, edge-to-edge preview with floating close and gallery controls matching
  the iOS layout. The dialog hides Android's system bars, with swipe access to
  reveal them temporarily. Closing the dialog returns to the normal app window.
- An application-owned gallery session retains its ordered file snapshot and
  settled page across activity recreation, including device rotation. It holds
  metadata only, avoiding activity/bitmap leaks and large saved-state Bundles.
  Closing the viewer, forgetting the identity, or resetting drive content clears
  the session. The session is not persisted across process death.
- The photo loading indicator has explicit fixed bounds, is centered and clipped
  within the viewer, and appears only for the active page without a cover.
- Preview downloads no longer write to the app-wide transfer indicator. Export
  and explicit download actions retain their existing progress reporting.

## Validation

- Offline production build, including release lint: successful.
- APK signature and alignment verified; signing certificate matches the prior
  mate30 installation.
- In-place installation succeeded; device reports 0.1.2 (4), non-debuggable.
- Static lifecycle review and whitespace checks completed. No tests were run,
  following the repository instructions; on-device rotation was not exercised.
