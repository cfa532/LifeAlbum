# WeChat backup deployment and validation

Date: 4 November 2026, Asia Shanghai.

## Installed configuration

The `wechat-ingester` branch includes local `main` through `1df27d3`, merged
in `f581adc`. The existing unrelated `.DS_Store` edit was preserved.

- **gen8:** the rebuilt receiver runs as `wci-serve.service`, enabled for boot,
  bound to `127.0.0.1:8787`. The running Leither root was discovered and its
  node identity checked against the enrolled receiver. Leither was not restarted.
- **Mac:** `~/.local/bin/wci` and the capture wrapper use the existing account,
  archive state, password file, and shared token. The hourly launch agent is
  loaded with a 3600 second interval. A companion SSH tunnel agent reconnects
  automatically while the Mac user is logged in and the node is reachable.
- **cPhone:** the merged, development-signed iOS Debug build is installed with
  existing account data preserved. Explicit debug launch flags exercise the
  same control client, archive parser, encryption, and Keychain as the UI.
- **Final backup setting:** on.

The installed Mac and gen8 binaries were checked against their corresponding
staged build hashes. The Android `direct` build also passed after the merge;
Android was not installed or exercised in this deployment.

## Live checks

| Check | Result |
| --- | --- |
| cPhone writes and reads back the shared switch | Passed for off and on |
| gen8 relays the phone setting to the Mac | Passed |
| Off prevents capture | Both the installed wrapper and a command with deliberately absent database, key, and password files exited without capture |
| Receiver access checks | Missing and incorrect tokens rejected; control allows GET only |
| Manual encrypted capture | 216 conversations and 211328 messages; 10 files uploaded and 777 unchanged |
| Hourly agent first invocation | Exit 0; 216 conversations and 211330 messages; 2 files uploaded and 785 unchanged |
| cPhone reads the scheduled archive | Passed; 216 conversations and 211330 indexed messages |
| Recent and older month reads | 1894 messages parsed from six month files across three conversations |
| Wrong archive password | Rejected |
| Wrong associated file path | Rejected |
| Altered encrypted file | Rejected |
| Derived archive key | Retained in cPhone Keychain |
| Plaintext backup status | Counts matched the decrypted index; computer matched the capturing Mac |
| Temporary password transfer | Deleted from cPhone after verification; absence checked |
| Final catalog scan | 15458 objects and zero orphan rows in both current and published versions |

The two additional messages in the scheduled run were present in the local
WeChat databases by that capture. The checks sampled message months; they did
not individually inspect every message or certify that the desktop contains
all history from the phone. Checks used the real cPhone account and reader
code; they were automated in-app checks rather than a tap-by-tap UI audit.

## Problems found and resolved

**Existing catalog damage.** Two existing entries referred to a missing WeChat
account folder, blocking catalog reads before the new switch could be saved.
The original folder path was recovered from an existing upload receipt. A
private snapshot of catalog metadata was saved on gen8 at
`/mnt/6T2/wechat-ingester/catalog-before-parent-repair.json`, then only the
missing folder hierarchy was recreated. Existing file rows and content were
retained. The catalog reloaded successfully and remained valid after repeated
captures. The original cause of the missing folder was not established.

**iOS small metadata reads.** The control/status reader requested 65536 bytes
even for smaller files, which failed strict HTTP range validation. It now
requests the listed file size and rejects empty or oversized metadata.

**Unreadable catalog during upload.** The ingester previously treated any
initial listing error as an empty destination. It now propagates unexpected
errors to retain overwrite protection. The regression test
`TestUploadStopsOnUnreadableCatalog` passed with the rest of the ingester's
available Go tests.

**Background connection and visibility.** The Mac now has a separate tunnel
launch agent and private capture logs under `~/Library/Logs/`. The hourly job's
initial run completed successfully; a full hour and machine reboot were not
used as timing or recovery tests. Service enablement and launch-agent settings
were inspected.

## Remaining work

- Encrypted attachment capture and native viewers are implemented. The live
  attachment transfer and full read-back verification are still in progress;
  the earlier table above documents the text-only deployment.
- Develop and test the Windows workflow before advertising Windows support.
- Resolve the previously recorded, unrelated repository-wide localization
  source gaps separately. Native builds passed and this feature's translations
  are present in all four supported languages.

See [the user manual](LEPAN_WECHAT_BACKUP_USER_MANUAL.md) for setup and daily
operation steps.

## Attachment backfill update (4 November)

The attachment-capable native readers and Mac capture are implemented. The
current live snapshot contains 217 conversations, 211819 messages, 1961 cached
avatars, and 44219 original attachments (7700084681 bytes), plus decoded photo
previews. `.dat` originals remain preserved. The image key was recovered from
the local cache, validated against real photo headers, and saved in an
owner-only Mac file; its value was never sent to the node.

History now uploads newest month first (November 2026 back to September 2025),
with each month's required packs accepted before its chat files. A separate
avatar object and native ciphertext/restored-file caches avoid transferring all
avatars with routine chat updates. Every restored attachment is checksum-checked.

Live read-back found that the identity service could return an older failed
staged metadata file instead of its replacement. The node correction ignores
failed receipts, selects the newest accepted receipt, and preserves CID-bound
reads. Both running node binaries were checked against the staged builds after
activation. Only the WeChat receiver and identity service restarted; Leither
was not restarted. The installer's initial incorrect health URL caused a safe
rollback; the corrected `/health` check passed on retry.

The full snapshot upload and read-back verification passed: all 789 chat
metadata files and all 1385 media packs were authenticated, then all 44219
original attachments (7700084681 bytes) were reconstructed with matching full
SHA-256 checksums. The encrypted stream read 1803 files / 11024493003 bytes
directly from gen8's durable ingress; already published objects used enrolled
receiver reads. Decoding and SHA checks ran on the Mac, without sending archive
keys to the node or writing plaintext restores. This proves durable stored
bytes, not that background IPFS/catalog publication has finished for every file.

The final cPhone read-back passed on the installed build: image, video, and
audio originals were restored through the app's actual reader; a photo decoded,
all three cache entries were reused, and six chat months were read. The original
keep-awake setting had been overwritten by the normal auto-sync observer; the
corrected observer keeps the explicitly requested check awake. Node calls are
queued per application, avoiding the observed “another request is still running”
rejection, and encoded ASCII file replies are decoded in runs.

Chat discovery now re-resolves the latest saved index instead of opening an
older published index. Open chat windows refresh their loaded months on focus
and while visible; previous messages remain during refresh. Bounded fresh reads
handle metadata replacement during capture. Sender-ID envelope prefixes are
hidden inside group-message bubbles while the display name stays above them.
A source-data audit found 119407 such group prefixes and 25280 photo messages
with both backed-up originals and decoded previews, out of 25291 photo messages.
The eleven remaining photo messages had no resolved local original in this
snapshot.

The restored Mac watcher observed the switch, captured the newest month first,
and completed another incremental upload: 217 conversations, 211874 messages,
1968 cached avatars, and 44256 originals (7705885639 bytes). The extra 37 originals
are from activity after the fully verified snapshot. The watcher now checks
once a minute and waits for the next hourly capture while the switch stays on.
A catalog paging correction was installed and its running binary hash checked.
Only the receiver restarted for that correction. No automated test suite ran.
Temporary decrypted database inspection copies were deleted.

iOS and Android direct builds compile. Mate30 is currently disconnected, so the
Android build was not installed or exercised on that phone. Windows cross-compiles, but Windows runtime setup
and end-to-end validation remain required. No automated test suite was run.


## Original attachment opening update (5 November)

The encrypted attachment metadata now retains the original filename, original
extension, and MIME type. File messages use WeChat's original title and fileext,
including when the local cache filename is opaque; older backups can still use
the saved message title and extension. Restores keep the original filename.
iOS supplies the corresponding Uniform Type Identifier to its share sheet, and
Android supplies the MIME type with a read-permitted content URI to other apps.
The filename and file extension are visible in attachment rows.

The iOS Quick Look bridge reloads only when the file changes, avoiding repeated
Office-renderer restarts during screen updates. Downloads show byte progress
and a retryable error if interrupted. Decoded photos open and share as regular media files. There is no separate
original-file action, and raw WeChat .dat containers are never downloaded by
the viewer or passed to other apps. Their checksum-verified payloads remain in
the backup. Attachments in chat have no surrounding bubble padding, background,
or tail on either native platform.

On the physical cPhone, the actual backup reader restored a 10617667-byte PPTX,
and the system Quick Look thumbnail renderer rendered its slide successfully.
The reader also restored a preserved .dat original. This exercised the real
backup and system document renderer; it was not a tap-by-tap share-to-PowerPoint
check. The signed Mac helper was updated for subsequent captures without
changing its application identity or its WeChat permission. No automated test
suite was run.


The final installed cPhone build also passed the decoded-media check at
2026-11-05T00:54:59Z: a backed-up JPEG rendered as image/jpeg, no raw-container
download was requested, and the PPTX rendered with the system type
org.openxmlformats.presentationml.presentation and its matching Office MIME
type. The app was then returned to a normal launch. Both final native builds
compiled; the Android build remains uninstalled while Mate30 is disconnected.


## Synced-page cached state update (5 November)

Inspection of cPhone's WeChat preference found a confirmed cached on value.
The view nevertheless disabled and faded its switch until each network read
completed, and initialized its backup summary as absent. Both native clients
now keep confirmed cached switches active during background refresh. Unknown
state shows loading instead of an off switch, and the last confirmed backup
summary is cached by account and content generation instead of briefly claiming
that no backup exists. Older in-flight reads cannot replace a setting changed
while the refresh was running. Read failures retain the previous confirmed
state. No automated test suite was run for this update.


## Chat pull-to-refresh update (5 November)

Both native chat viewers revalidate the latest conversation index and monthly
message files on pull-to-refresh. iOS coalesces concurrent refresh requests and
waits for an in-progress earlier-month load; Android serializes those reads and
adds the pull gesture with a refresh indicator. Loaded month names determine
the retained range, so a newly added month cannot displace previously loaded
history. Failed reads retain the displayed messages. Loading earlier history
adds one calendar month, without a fixed number-of-messages limit. Refresh
reads messages already captured by the Mac; it does not change the hourly
capture schedule. No automated test suite was run for this update.


## Cached WeChat pages (5 November)

The native clients retain parsed conversation lists, loaded message months and
conversation scroll position, and attachment-gallery listings in memory. The
first rendered frame uses a memory snapshot when available. After an app
restart, encrypted local snapshots are restored before network discovery or
refresh begins. Refresh failures keep each account's previous usable data.

Persistent snapshots use AES-GCM with the device's Keychain/Keystore key,
authenticating their account, content generation, and logical page name.
Message and gallery names include the archive-key fingerprint. Cached chat-list
accounts are shown only while their saved archive key is still available and
matches its fingerprint. Shared avatar tables are serialized once per account,
rather than once per conversation. Clearing the cache and signing out clear
page memory and disk snapshots; an epoch rejects late writes from earlier
requests. Snapshots live in disposable cache storage and may be evicted, while
node backups are unaffected. iOS shares its existing media-cache budget;
Android limits disposable page snapshots to 512 MiB with normal cache expiry.

Both native builds compile. Device installation is limited to cPhone while
Mate30 remains disconnected. No automated test suite was run for this update.


## Chat-list avatar display (5 November)

The chat rows previously began with nil images and decoded their avatar after
the row appeared, even when their page and image bytes were cached. Rows now
use the shared decoded-avatar cache in their initial state. Cached chat-list
snapshots also retain prepared thumbnails for the initial viewport, and disk
restoration prepares these before publishing the rows. The remaining avatars
still decode on demand; the viewport preparation is not a backup-count limit.
The decoded thumbnail map is memory-only and excluded from encrypted snapshot
serialization. List rows and message avatars share the decoder on both native
platforms. Cache clearing invalidates decoded images and rejects late decoder
writes. iOS and Android direct builds passed; no automated test suite was run.


## Pull-down also loads earlier history (5 November)

The user clarified that “new messages” when pulling down means previously
unloaded earlier messages, as added by the top Load earlier messages button.
The clarified final behavior separates the directions: pull down at the top
adds one earlier calendar month, while pulling up at the bottom fetches newer
backed-up messages. Each direction shows its own loading indicator. Periodic background refreshes still update the currently loaded range
without expanding it. iOS captures read dependencies before creating tasks so
a queued refresh and an earlier-month read cannot wait on one another.

Individual conversations already retain their loaded messages, months, and
reading position in the encrypted page cache. Its namespace and scope do not
include the app version, and normal installations use in-place updates rather
than removing the app. No version-upgrade code clears this cache. Process
memory is rebuilt after an update, while the saved snapshots are restored.
Explicit clearing/sign-out, content reset, expiration, and cache eviction can
invalidate snapshots. No automated test suite was run for this update.


The final gesture mapping uses native top pull-to-refresh for earlier history
and bottom overscroll for newer messages. iOS detects an upward pull beginning
at the bottom; Android observes unconsumed upward user scroll at the bottom and
triggers on release. Ordinary swipes through the middle do not request newer
messages. Repeated newer-message requests coalesce, while older-message reads
are serialized. Both actions persist the resulting conversation snapshot.
Earlier-history loads revalidate the month index so newly completed backfill
months can be discovered. No automated test suite was run.


## Returning from a conversation to the list (5 November)

Following the report of intermittent unresponsive list scrolling, source review
identified a custom SwiftUI DragGesture in the conversation and repeated
synchronous Keychain reads during chat-list reconstruction and snapshot saves.
The iOS pull-up action now passively observes that conversation's native scroll
view pan recognizer. It creates no new recognizer, changes no scroll delegate,
and disconnects on disappearance/removal. Normal navigation and list scrolling
continue to use the system's existing recognizers.

Cached list display rows and unlocked-key references are prepared once on a
background executor, alongside the avatar thumbnails. View reconstruction reads
only that prepared state. The disk-cache actor now owns wrapping-key reads and
creation, so leaving a chat does not perform Keychain work on the UI thread.
The attempted switch to ID-based chat navigation broke row taps in the
existing navigation stack. It was reverted after the user reported it. Rows
again use their direct NavigationLink destination, which passes the selected
chat and its unlocked key directly to the conversation.
The encrypted disk-cache format and its saved messages remain compatible.
Validation is compilation and static review; no automated test suite or
physical-device gesture walkthrough was run for this update.


## Chat tap navigation correction (5 November)

Restored direct destination-based NavigationLink for chat rows and removed the
new route type and destination registration. This corrects the regression
introduced while addressing scrolling. The passive native scroll observer and
background Keychain/cache preparation remain. Validation is compilation and
static review; no automated test suite was run.
