# Device-name saving and iPhone Files refresh

Android 0.1.14 (16) and iOS 0.7.25 (40) address device-name feedback and stale
Files listings during photo backup.

## Observed state

Read-only inspection found Mate30 already saved in minipc's device registry and
displayed in Android Settings. The old editor dismissed immediately after
starting a save; its shared mutation helper could silently ignore that save
while another action was busy. Settings did not reconcile the current device's
label from the node.

The two Android screenshot uploads were present in the node's published
catalog. It contained eight Files entries, including folders, with no pending
Files uploads. The iPhone's Files cache still contained six entries from 09:41,
while its backup cache was updated at 10:16. The missing entries were a
screenshot in the Files root and the newer screenshot under Shared.

## Changes

- Android Settings and My devices now share an asynchronous name editor that
  stays open while saving and retains the draft on failure. Renames no longer
  depend on the unrelated global busy flag. The local encrypted identity is
  saved before publishing its new name to the UI. Device-list responses refresh
  the current device's saved label, with revision guards against stale reads.
- iOS backup receipts and backup listing updates now invalidate only backup
  reads. Previously they advanced the same revision used by Files refreshes,
  silently discarding a Files response when a photo backup completed while it
  was in flight. Files refreshes can now finish and notify Apple's Files app
  while backups continue. Manual mutations retain their existing protections.
- The shared iOS listing client restarts a paginated listing when the node
  reports a changed catalog cursor, up to three attempts, matching Android.
  A response without an objects list is reported as an error.
- Apple's Files extension consumes an initial anchor snapshot only once.
  Subsequent first-page requests fetch a new listing instead of reusing the
  enumerator's old snapshot indefinitely. Subsequent pages still use one
  consistent snapshot. See Apple's
  [File Provider enumeration documentation](https://developer.apple.com/documentation/FileProvider/defining-your-file-provider-s-content).

## Validation and installation

Android release compilation, release lint checks, APK alignment and signature
verification passed. The iOS signed device build, including the Files extension,
and signature verification passed. Both updates were installed in place on
mate30 and cPhone, and their installed version numbers were read back. Android's
first-install date was unchanged. No tests were run, and no files were uploaded,
deleted, or moved for diagnosis. The node service was not replaced or restarted.
After installation, iOS denied launching LePan because cPhone was locked.
Post-installation listing refresh and Apple Files visibility therefore still
require opening the app after unlocking the phone.
