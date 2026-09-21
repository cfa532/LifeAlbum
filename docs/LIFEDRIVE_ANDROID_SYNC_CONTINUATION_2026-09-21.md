# Android photo-backup continuation — 2026-09-21

## Cause found on mate30

Photo backup was enabled, media and original-location permissions were granted,
and standard Android background app-ops were allowed. The app had 1,527 current-generation
photo receipts. Its saved status said it would continue in the background, but
both backup jobs were waiting for retry delays: their WorkManager attempt counts
were 9 and 12, with roughly 48 and 20 minutes still to wait at inspection.

`BackupWorker` returned `Result.retry()` whenever its normal eight-minute budget
expired, including passes that had successfully saved photos. Repeated partial
passes therefore accumulated exponential failure backoff. The same counter was
also used to limit retries after actual errors.

## Change

- Persist a fresh one-time continuation before returning success at the normal
  time limit. Each continuation requests a ten-second minimum delay and starts
  with zero failure attempts; Android still controls scheduling and quotas.
- Append continuations to the unique per-source chain. Keep the existing file
  lock, receipts, upload checkpoints, Wi-Fi policy, and separate Photos/Files
  jobs. Genuine failures retain bounded exponential retries.
- Resume enabled backup sources when the app enters the foreground. Replace a
  waiting retry when appropriate, but leave running work alone. Honor explicit
  Stop sync, disabled sources, account changes, and drive-reset confirmation.
- Count Saved receipts using the current content-generation prefix instead of
  the obsolete prefix. Localize backup notification titles and file progress.

The scheduling approach follows Android's documented
[WorkManager chaining](https://developer.android.com/develop/background-work/background-tasks/persistent/how-to/chain-work).

## Installed build and validation

Android **0.1.1 (3)** was built with `:app:assembleRelease`, including the required
release lint task. APK alignment and signature verification passed. Its signing
certificate matches the previously installed APK; it was installed with `-r`
without uninstalling or clearing data. Device package metadata confirms version
3 and a non-debuggable Release application. This development-device release uses
the existing local signing identity; it is not a store publication.

The app reopened with its existing account and Chinese interface. Background
photo upload resumed, and its notification advanced through additional files
while the app was not foregrounded. The original job finished at eight minutes;
the continuation began preparing approximately eleven seconds later and resumed
saving photos without reopening the app or tapping Sync now.

Huawei also refused the successor's JobScheduler service binding, even though
WorkManager continued the successor inside the existing process. The device's
LeDrive launch-management dialog showed automatic management enabled and all
three manual permissions disabled. Switched this app alone to manual management
with auto-start, associated launch, and background activity enabled, and saved
the setting. Standard Android app-ops alone had not revealed this OEM restriction.

No test suite or synthetic uploads were run. Process-death and reboot recovery
were not exercised against the user's active backup.
This observation does not establish that the entire photo library has finished.
