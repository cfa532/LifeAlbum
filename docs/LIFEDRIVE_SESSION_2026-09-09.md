# Session record, 2026-09-09

Status at the end of the measured session: the identity service answered every
allowlisted operation except `storage_set_limit` without re-entering Leither's
interpreter. MiniPC runs that binary; the branch is `codex/household-users-mobile-setup`. See the
[household design](LIFEDRIVE_HOUSEHOLD_USERS.md) for the architecture and the
[service notes](../apps/lifedrive-identity/README.md) for the rule this session
established.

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
completed; no tests were run, and this follow-up has not been deployed to MiniPC.

## Remaining

- Deploy and exercise the native `storage_set_limit` update on MiniPC.
- Video covers render only from a fully cached file, so an unopened video keeps
  its icon. The agreed direction is a bounded fetch — enough for the header,
  index and one frame — with the poster generated on the device and the fetched
  portion left in the partial cache.
- `object_move`, `object_copy`, `object_trash`, `trash_restore` and
  `object_purge` were ported and build, but only folder creation and upload were
  exercised. Browser pairing, invitations, sharing and upload links have not
  been re-checked since the port.
- The MApp and the service now hold two implementations of every read and write.
  Nothing enforces that they agree.
