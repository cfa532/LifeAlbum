# Android prepared-image preloading — September 22, 2026

Android 0.1.11 (13) addresses the remaining fullscreen photo delay reported
after 0.1.10. Code review found that the preloader only downloaded originals;
an already-composed neighboring page checked the disk once and did not observe
download completion. It could therefore show its thumbnail until selection,
then begin decoding the original. This is a confirmed gap in the display path,
not a measurement of how much background backup contributed to the reported delay.

The gallery now shares one download-and-decode job between the current page
and each of the next two media files. Completed results are observable, so
offscreen pages display the prepared bitmap as soon as it is available.
Selecting a prepared photo reuses that bitmap, and selecting an unfinished
preload joins its existing job. Prefetch still starts only after the current
photo is decoded or the current video is prepared, follows listing order, and
does not wrap at the end.

The prepared-result map retains only the current item and next two media
files. Decoding uses power-of-two sampling with both dimension and pixel
budgets, accounts for EXIF orientation, and prepares the bitmap for drawing.
Each decoded image is limited to roughly one twenty-fourth of the app heap,
capped at 16 MiB. Existing composed pages may retain their displayed bitmap
until the pager releases them. Original files remain available for export.
Closing or backgrounding the gallery cancels its work and clears the shared
prepared results. Downloads and decoding continue to take priority over new
automatic-backup requests.

Preload diagnostics record selection cache hits, file-load duration, decode
duration, and exception class only; they contain no filenames, paths, account
identifiers, or credentials. A failed speculative job can be retried when its
item is selected.

Release compilation and static lint passed (zero errors; existing lint
warnings remain). APK alignment, release version, non-debuggable status, and
the existing device signing certificate were verified. No tests or swipe
performance measurements were run.

Installed 0.1.11 (13) on mate30 as an in-place upgrade. Device inventory
confirms the new version and the unchanged September 16 first-install date;
the application was not uninstalled and its data was not cleared.

## Backward browsing follow-up: 0.1.12 (14)

The prepared-image window now includes the previous two media files as well
as the current item and next two. Recently viewed images stay decoded when
the user reverses direction. As that window moves backward, older originals
are decoded from the disk cache before their pages become active. Backward
preparation does not download missing files; forward preloading still fetches
only the next two media files after the current item is ready.

Every composed image page checks for a prepared image or cached original
before loading a thumbnail. A cached original is decoded directly without
flashing its lower-resolution cover first. Foreground selection joins the
same preparation job; if a disk-only lookup misses, it performs the normal
foreground download. The existing per-image decoded-memory limit remains in
place, and results outside the five-item window are released.

Release compilation, static lint (zero errors), signature and APK alignment
checks passed. Installed 0.1.12 (14) on mate30 as an in-place upgrade, verified
by device package inventory. App data was preserved. No tests or on-device
swipe-behavior checks were run.
