# Android backup-folder crash — 2026-09-22

The connected mate30's crash buffer recorded an `IllegalArgumentException`
from Compose's lazy grid at 10:33:42: a backup photo year folder had the same
item key twice. Opening the archive displayed those duplicate rows and
terminated the app.

The identity service appends staged-upload objects and their ancestor folders
to the final listing page. `includeStagedUploads` checks for duplicates within
that page, so an ancestor already returned on an earlier catalog page can
appear again. Android previously concatenated all pages unchanged.

Android now accumulates listing pages by storage area and read path, retaining
the first row, its catalog revision metadata, and its original ordering.
Cursor completeness checks and retries still apply to the full listing.
Cached Files, Backups, and Trash listings also remove duplicate identities
before entering observable state, covering offline reopening and automatic
refreshes that reuse a saved listing. Distinct device paths remain separate.

Android **0.1.6 (8)** was installed over **0.1.5 (7)** on mate30 using the same
existing local development certificate. The in-place installation succeeded,
and the package manager reports version 0.1.6, code 8, non-debuggable. No app
data was cleared. This is a device release build, not a store publication.

Validation: offline release build and release lint passed; APK signature,
certificate match, alignment, and source whitespace checks passed. No tests
were run, and opening the folders after installation was not exercised.
