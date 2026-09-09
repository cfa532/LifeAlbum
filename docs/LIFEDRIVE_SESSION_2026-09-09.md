# Session record, 2026-09-09

Historical record of the September 9 diagnosis, fixes and live checks. The final
development build serves every allowlisted operation without re-entering Leither's
interpreter and includes the later quota, Settings, file-operation and poster
changes. See [current staging status](LIFEDRIVE_STATUS.md) for the final binary,
installation boundaries and open work. Process IDs and checksums below describe
the individual stages, not the currently running process.

Architecture: [household design](LIFEDRIVE_HOUSEHOLD_USERS.md).
Implementation: [identity-service guide](../apps/lifedrive-identity/README.md).

## The fault

Every reported symptom for two days came from one cause. "LifeDrive did not
respond" while the node answered `GetVar` in milliseconds; a folder that would
not create; My devices empty for the best part of a minute; video that would not
start. They were the same deadlock seen from different screens.

Leither runs a published application's Go code in one `ixgo` interpreter. A
public request arrives as the `household_request` MApp entry and occupies that
interpreter for as long as it waits on the identity service. The service then
asked Leither to run another MApp entry — `access_check`, `folder_create`,
`health` — which could not start until the request waiting for it had finished.
Neither did. The 60-second client timeout released it, and for that whole minute
nothing else could run either, so a stalled operation made every unrelated
screen look broken.

Measured in `Leither.log`, where `hasGo() true` marks a call resolved and
`xgoApp.RunMApp` marks it starting:

```
10:12:19  hasGo() true
10:12:33  hasGo() true
10:12:50  hasGo() true
10:13:04  xgoApp.RunMApp      <- 45 seconds
```

Before any of this, 6.9% of dispatches waited five seconds or more, the worst
117 seconds.

## What was done

Reads moved first (`access_check`, `drive_open`, `drive_list`, `file_get_info`,
`file_read`, `trash_list`), then mutations (`folder_create`, `object_move`,
`object_copy`, `object_trash`, `trash_restore`, `object_purge`), then `health`,
`storage_get` and the uploads. All are served in the service through native
MiMei RPC, which does not enter the interpreter.

Mutations stage under `/lifedrive-work/<drive mid>` and commit with `FilesFlush`
then `MFSetCid`, exactly as the MApp's versions do. `MMBackup` follows the
upload scratch MiMei's commit — `MFSetData` writes `cur` and only a backup makes
`last` resolve — and must not follow the drive's, because `MFSetCid` backs up
internally and a second backup would overwrite the tree just set.

Supporting fixes made along the way:

- The service held one mutex across every Leither call in a request. It is now
  held for its own maps and released across the I/O. Leither serialises commits
  to a MiMei itself: tested with a throwaway MiMei, six writers and 96
  concurrent write-and-commit cycles, no errors and never a torn value.
- A session Leither forgot on restart failed every native read until it aged
  out. A read that fails on a cached session now retries once on a fresh login.
- Sessions are reused for their real lifetime. `lpki signppt` counts in
  **minutes**, not hours; the passport bounds only how long it may be presented,
  and one session was observed serving requests over 44 minutes.
- `file_get_info` fell back to `application/octet-stream`, which AVFoundation
  reads as an unknown container — a crossed-out play button on a file whose
  bytes were arriving correctly. It falls back to the filename instead.
- Video ranges are fetched through the ticket route in one HTTP request per
  span rather than one RPC per 512KB.

## Verified

| | |
|---|---|
| Cold start into My devices | Both devices and the member on first open; `devices.list` completes in one second |
| Folder creation | Committed to the drive, zero interpreter entries |
| Upload | 325,830-byte file committed at its exact size, zero interpreter entries for the session |
| Video playback | Plays from a cleared cache; one uncached read summed to exactly the file's 11,077,253 bytes |

## Measurement lessons

Two wrong turns worth recording, because both looked like progress.

**Counting interpreter entries is the wrong measure.** Raising the video span to
8MB cut entries from 48 to 25 and was reported as an improvement. It made things
worse: a span is served inside one MApp entry that holds the interpreter until
the whole span has been read out 512KB at a time, so sixteen round trips held it
and everything queued. Waits of five seconds or more went from 1.9% to 8.4% of
dispatches, nine over thirty seconds. Occupancy is the cost, not entry count.
The span is back to 1MB.

**Naming what remains from memory was wrong three times.** `storage_get` was
called rare when Settings requests it on every open, and `health` was never
checked at all — each was found only after the user reported the symptom again.
The remaining caller should be read out of the allowlist in `main.go` and
compared against what `native_reads.go` and `native_writes.go` handle.

## Follow-up: native quota update

The source now ports `storage_set_limit` to the identity service's native path:
positive whole-GB validation with overflow protection, rejection below reported
repository usage, and atomic replacement of `Datastore.StorageMax` with unrelated
configuration preserved. Household administrator authorization remains in the
service dispatcher. The response reports that applying the quota requires an
operator restart; the service does not restart Leither.

The request dispatcher now rejects missing native handlers instead of falling
back to `RunMApp`. Only the startup compatibility probe still calls `RunMApp`,
before the service begins accepting requests. Go compilation and static review
completed; no tests were run.

The identity binary built from source commit `28e2827` was then deployed to
MiniPC on 2026-09-09. Only `lifedrive-identity.service` was restarted. The new
process at that stage was `2868413`, reported healthy, and its executable checksum matched the
uploaded Linux amd64 build:

```text
cd5033e47337843ef662ed9356ae97f2a262f27a22fcd2ab3f0da6d484f34b7f
```

Leither's process remained `2774643`. The previous identity binary is preserved
at `/mnt/tweet/tweet/lifedrive-identity/storage-limit-upgrade.6zaBwV/lifedrive-identity-linux-amd64.previous`.
No quota was changed during deployment. The user subsequently confirmed that
the storage limit updates, but reported the missing restart toast in the phone
app. The iOS source now shows a six-second success toast instructing the user to
restart Leither, and keeps the same instruction in the Settings footer. This
requires an updated phone build. The server deployment was a direct staging-node
binary update, not an npm release.

## Follow-up: repository usage decoding

The user reported that Settings showed zero used storage. A read-only native
`RepoStat` call on MiniPC returned approximately 184.47 GB, with Hprose field
names `repoSize`, `storageMax` and `numObjects`. The identity service looked for
capitalized Go names and silently converted missing fields to zero. This also
bypassed the below-usage quota check and hid a pending restart on settings reload.

Both storage operations now share strict decoding of the native fields, accepting
the wire names and the original Go names. Missing or malformed fields leave usage
unavailable rather than inventing zero. Usage is Leither's repository-wide byte
count, not a sum of visible LifeDrive files or total operating-system disk usage.

The production storage-read path was queried against MiniPC without changing its
quota and returned `used_bytes=184469910798`, `object_count=791607`,
`storage_max=700GB`, `usage_available=true` and `restart_required=true`. The Linux
binary was built and deployed, and only the identity service was restarted. Its
executable checksum at that stage was
`8ee3a1d11e066c37080783c05646310529d7468da7065accd020e026886e3946`.
The previous binary is preserved under
`/mnt/tweet/tweet/lifedrive-identity/usage-fix.R2z4lP/`.
No tests or quota mutations were run; live verification was read-only.

## Follow-up: Settings editor interaction checks

After the user authorized tests, both editors were exercised in the paired
signed iPhone 17 simulator against MiniPC. The popovers were visibly clipped,
including after a first anchoring correction when the software keyboard opened.
Both editors now use a shared native modal-sheet presenter. Profile editing,
quota −/+, large numeric entry, Save, Cancel, keyboard layout, server rejection,
and success toasts were checked interactively. Original profile content and the
700 GB quota were restored. See the [verification record](LIFEDRIVE_IOS_SETTINGS_VERIFICATION_2026-09-09.md)
for individual results and the simulator-only deployment boundary.

## Device-name follow-up

Settings now shows an editable **Device name** row with
the same Save/Cancel sheet pattern as Username. The shared rename path updates
Settings and My devices optimistically, rolls back request failures and saves
the confirmed label locally without replacing identity keys. Refreshing either
screen synchronizes a name changed on another device. Ordinary devices can
rename themselves; other management operations retain their manager check.
Go and signed iOS builds passed. On the paired simulator, a temporary name was
saved, appeared in both screens and survived relaunch; renaming through My
devices then restored **My iPhone** in Settings. No failure or non-manager-device
interaction tests were run. MiniPC's service update is active (PID `2947410`),
with its previous binary under `device-name-upgrade.7DxrlY/previous`.
Leither remained PID `2774643`. The app update is installed in the simulator.

## File-operation and video-poster follow-ups

Optimistic folder creation, rename, move, copy and deletion, selective success
feedback and removal of Open from folder context menus were committed as
`843002a`. User feedback accepted the behavior; build/static checks passed.
No dedicated automated regression suite was run for these changes.

Shared node-generated posters superseded the initial per-device bounded-fetch
proposal. They were installed on MiniPC and in the simulator, then retained in
the later device-name build. See the [poster verification record](LIFEDRIVE_VIDEO_POSTERS_2026-09-09.md)
for real-video results, cache reuse and format fixtures.

Settings was subsequently simplified: Username shares the Storage section with
Used and Limit; Profile and About were removed. The earlier About tests are
preserved as historical evidence in the Settings verification record.

## Remaining

The consolidated [current-status page](LIFEDRIVE_STATUS.md#evidence-and-remaining-verification)
tracks outstanding acceptance and deployment boundaries. In particular, the
latest iOS changes still need physical-device installation, and these direct
MiniPC updates are not an npm installer release.
