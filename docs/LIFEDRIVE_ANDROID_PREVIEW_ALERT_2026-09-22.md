# Android fullscreen timeout alert — September 22, 2026

The user reported a blocking `timeout` alert over an already visible photo on
Android 0.1.7. The viewer rendered the application-wide `model.message`, so any
failed request could interrupt it. Image loading itself reports failures through
the preview's local error state or a toast when a cover is available; it does
not produce this global dialog. The screenshot does not identify which request
timed out.

Background device-label reads when entering Synced, foreground device checks,
approval polling, and connection-recovery settings/device reads previously used
the same modal error path as explicit actions. They now retain cached values
quietly on failure. Explicit Settings and My devices reads keep error reporting.

The refresh after a confirmed deletion now uses background error handling and
forces revalidation even when the backup sync token has not changed. A queued
forced refresh also bypasses that token check. Failed mutations still restore
their optimistic changes and report the failure.

Each media-preview session now owns its action error. Work started in that
viewer reports there only while the same viewer remains open; otherwise the
error remains available on the main screen. Errors from underlying screens no
longer appear as modal dialogs over the photo. Image-loading errors retain their
existing local presentation.

Android **0.1.8 (10)** was installed in place on mate30 with the same signing
certificate as 0.1.7, preserving app data. Release compilation, release lint,
APK signature/certificate comparison, alignment, and whitespace checks passed.
No tests were run. This change fixes error routing; it does not establish or
eliminate the underlying node/network timeout. Fullscreen browsing after the
update remains for user confirmation.
