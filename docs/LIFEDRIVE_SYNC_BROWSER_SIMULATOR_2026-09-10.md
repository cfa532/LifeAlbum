# Synced browser simulator verification

Date: 2026-09-10.
App source: `05c0a73` on `codex/ios-sync-download`.
Device: existing paired iPhone 17, iOS 26.4 simulator.
Bundle: `uk.inoku.lifedrive`.

Installed the compiled development build without erasing the simulator or its
app data. No node service deployment was performed.

## Live UI observations

- The bottom bar displays Files, Synced and Settings, with Synced in the middle.
- The Synced page shows separate Photos and Files entries and an Auto sync
  settings link. The settings screen was observed with Photos copying and Files
  off; the agent did not change either source's consent.
- The Photos entry changed from no listed backups to one backup folder as the
  running sync published copies. Its device page displayed **This device**.
- The Photos folder displayed three synced JPEGs with thumbnails and sizes.
  Opening one displayed the full photo; closing it returned to the same grid.
- Back navigation returned from the grid to the device backup page and then to
  the Synced app list.
- Opening Files displayed the expected **No Files backups listed** empty state
  with instructions to refresh or configure sync.

The user also interacted with the simulator during this session. These are
observed screen outcomes, not a claim that every transition was driven by an
automated UI test. A pull-to-refresh gesture was attempted, but its completed
outcome was not verified before the user navigated elsewhere.

## Automated simulator checks

Compiled and ran [SyncArchivesChecks.swift](../apps/lifedrive-ios/Tests/SyncArchivesChecks.swift)
against the production `SyncArchives`, `SyncSource`, `DriveObject` and Hprose
models as a simulator executable. All seven checks passed with exit status 0:

1. Photos and Files remain visible with empty listings without inventing paths.
2. Photos and Files retain separate archives across two device roots, with the
   current device first.
3. Older iOS backups join the proper source and retain their legacy label.
4. Existing future-app folders appear without registering sync adapters.
5. Ordinary drive folders, nested selections and files do not become app roots.
6. The current device's opaque saved destination remains supported.
7. Removed archives do not remain after a fresh listing.

These fixtures stay in memory. They do not connect to the node, create backup
folders, upload files or simulate server authorization. Reproduction commands
are in the [test guide](../apps/lifedrive-ios/Tests/README.md).

## Remaining coverage

No issue was found in the checked paths. Populated Files browsing on the node,
actual second-device archives, legacy archives on a live node, identity-change
navigation, and offline/refresh failures still require live verification.
Photo Download was not repeated; its earlier simulator video-save evidence
remains separate. No physical-iPhone verification was performed.
