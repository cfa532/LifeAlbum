# Sync archive discovery checks

Run only when tests are requested. The executable uses the production models
with in-memory directory listings and never connects to a node. This supplements
interactive navigation checks; it is not an end-to-end sync or authorization test.

From the repository root, with a simulator already booted:

```sh
LIFEDRIVE_CHECK_WORK=$(mktemp -d /private/tmp/lifedrive-archive-checks.XXXXXX)
LIFEDRIVE_CHECK_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
LIFEDRIVE_CHECK_ARCH=$(uname -m)
xcrun --sdk iphonesimulator swiftc \
  -sdk "$LIFEDRIVE_CHECK_SDK" \
  -target "$LIFEDRIVE_CHECK_ARCH-apple-ios18.0-simulator" \
  -module-cache-path "$LIFEDRIVE_CHECK_WORK/module-cache" \
  apps/lifedrive-ios/LifeDrive/Core/Hprose.swift \
  apps/lifedrive-ios/LifeDrive/Models/DriveModels.swift \
  apps/lifedrive-ios/LifeDrive/Core/SyncSource.swift \
  apps/lifedrive-ios/Shared/DriveAreas.swift \
  apps/lifedrive-ios/LifeDrive/Models/SyncArchives.swift \
  apps/lifedrive-ios/Tests/SyncArchivesChecks.swift \
  -o "$LIFEDRIVE_CHECK_WORK/checks"
xcrun simctl spawn booted "$LIFEDRIVE_CHECK_WORK/checks"
```

If several simulators are booted, replace `booted` with the target device UUID.
Success prints `All 7 sync archive checks passed.` and exits with status 0.
A failed assertion exits unsuccessfully and identifies the unmet condition.

## Preview regression checks

`EmbeddedImagePreviewChecks.swift` compiles alongside
`LifeDrive/Core/EmbeddedImagePreview.swift` with the same simulator SDK/target
flags above. Run its executable with `simctl spawn` on the paired simulator.
It checks both TIFF byte orders, every truncated prefix, invalid offsets,
non-EXIF images, and 1,024 deterministic malformed inputs.

A Debug app launched with `--preview-checks` runs `PreviewChecks` against the
existing paired account. It creates no node files or folders. It uses a separate
empty thumbnail cache, reads existing images/videos in Files and Backups, and
writes `Documents/preview-checks.json` with byte counts, timings, cache results,
and pixel comparisons for selected PNGs and larger JPEGs. Temporary derivative
cache files are removed when the check finishes. Reads for reference comparisons
are counted separately from the preview itself. Some checks mark the preview
store as transferring to verify the foreground request is not blocked; this is
a scheduling check, not an actual concurrent upload benchmark.

`--heic-preview-checks` limits that diagnostic to three existing HEIC/HEIF photos
in Backups, keeps the phone awake, and writes `Documents/heic-preview-checks.json`.
It checks cold thumbnail generation and compares the result with a complete
original decoded by ImageIO. It creates no node files or folders.

`--cleanup-files-checks` is separate and mutates only recoverable Trash: it finds
old root-level diagnostic names, verifies that each is empty or contains only
the exact synthetic bytes produced by `FilesIntegrationCheck`, then moves those
folders to Trash. User-added or changed contents are skipped. A Trash name
collision preserves both copies using a unique cleanup name. Results are written
to `Documents/files-check-cleanup.json`. Normal launch runs neither diagnostic.
Future successful Files integration checks clean up their own generated folder.
