# Android navigation after deletion — September 22, 2026

After the MiniPC session recovery fix, the user reported that backup deletion
no longer produced an error, but folder taps stopped responding temporarily.
The Android file tiles disabled all clicks while `AppModel.busy` was true.
A single-item deletion held that flag through both the complete live listing
and the complete Trash listing, including pagination and any read retries.

Folder and preview navigation now remains available while a mutation runs.
Mutation menu actions retain their existing busy guard. Once a single-item
Trash or permanent deletion is confirmed, its optimistic removal stays in
place and listing refresh runs independently of the exclusive operation.
Refresh uses the existing identity/revision checks and queued refresh behavior;
an unsuccessful mutation still restores the original lists.

Android **0.1.7 (9)** was installed over **0.1.6 (8)** on the connected mate30
using the same signing certificate and an in-place installation. App data was
not cleared. This update changes only the Android application; the previously
deployed MiniPC session fix remains in place.

The release build and release lint passed. APK signature, certificate match,
alignment, and source whitespace checks passed. No tests were run and no
backup item was deleted for verification. Post-delete navigation on the phone
remains to be confirmed by the user.
