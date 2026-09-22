# iOS cached backup device names — September 22, 2026

iOS 0.7.25 (39) preserves `sync_root` in the cached device display metadata.
The backup folder list resolves a device label by matching this field to the
archive's device root. Previously, the node-info cache retained `label` but
discarded `sync_root`, so a restored listing could show the stable folder code
even though the phone had already learned the device name. A successful live
device refresh temporarily restored the association, but it was lost again
when those rows were saved and reloaded.

The display-metadata allowlist now includes the backup root. Existing cache
files remain readable, and account/device scoping and cache removal behavior
are unchanged. An older cache cannot reconstruct a discarded association; the
next successful device refresh in Backups or My devices saves the association
for subsequent launches and offline browsing. No backup paths are renamed or
device identities inferred from folder codes.

Release compilation, signature verification, app/extension version checks,
and whitespace checks passed. Installed 0.7.25 (39) on cPhone as an upgrade
and verified the installed build through device inventory. No app data was
cleared. No tests or on-device backup-name checks were run.
