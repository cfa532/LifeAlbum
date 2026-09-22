# iOS duplicate backup folders — September 22, 2026

The user reported duplicate Android-device backup folders in the iOS browser.
The iOS listing client concatenated paginated rows without deduplication, as
Android did before its 0.1.6 fix. The service's final page can append staged
upload ancestors already present in earlier catalog pages.

Live Files, Backups, and Trash listings now keep the first row for each storage
area and read path, preserving ordering and the catalog row. Saved listing
caches apply the same normalization when decoding both current and legacy
formats, and when saving. Existing cache duplicates disappear on relaunch,
including while offline. Different device paths, storage areas, and Trash
paths remain distinct; filenames and content IDs are not used to merge rows.
No stored backup data is changed or deleted.

Signed iOS **0.7.25 (35)** and its matching Files and Share extensions were
built and installed in place on **cPhone**, replacing build 34. Existing app
identity, pairing and data were preserved. Release compilation, signature
verification, embedded version checks, and whitespace checks passed. No tests
were run; the duplicate-folder presentation remains for user confirmation.
