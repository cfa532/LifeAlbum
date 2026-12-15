# gen8 after the Leither V0.24.87 update: check of 2026-12-14

**For:** discussion on 2026-12-15.
**Node:** gen8. Leither V0.24.87 started at 22:40:27 CST (14:40 UTC); the identity
service restarted with it.
**Checked:** 23:40–23:46 CST, from logs, `iostat` and `/proc/<pid>/io`. This was
read-only. No test data was written: ordinary catalog writes produced five backups
in the hour, so none had to be triggered.

Leither's log, and now the identity service's too, print local time (CST). Earlier
today Leither's log was in UTC, so add 8 hours to the times in the backup-cost
documents to compare them with this memo. Times below are CST.

## What improved

- **Log volume.** The log level is now info, so the per-reference debug lines are
  gone. The whole first hour logged 3,743 lines; before the update, a single catalog
  backup logged about 15,700.
- **The disk is quiet between backups.** `/mnt/6T2` (sde) was at 0–14% utilisation,
  and 1.9% over one 60 s sample, during which Leither wrote nothing.
- **No checkfail** since the restart.

## Issues to discuss

### 1. One backup took 3 min 22 s, and LifeDrive's 3-minute deadline gave up on it

- At 23:21:48 the identity service opened the catalog and started the backup.
  Leither's `BACKUP-TLOG-DIAG` line is at 23:22:03 and `DelVers` at 23:25:10.
- At 23:24:48 the identity service logged `LifeDrive catalog backup failed;
  retrying failures=1 … Client.Timeout exceeded`. `MMBackup` has a 3-minute
  deadline (`commitClient` in `apps/lifedrive-identity/runtime.go`).
- Leither finished the backup anyway. Because LifeDrive waits twice the length of
  the previous attempt before the next one, the next backup started 6 minutes later,
  at 23:30:48. So there was no damage, only a false failure in the log and a delay
  in publishing. For those 3+ minutes the catalog was locked against writes.
- At info level the log cannot show which phase was slow. During that window Leither
  was repeatedly syncing `heWgeGkeBX2gaENbIBS_Iy1mdTS` (not a LifeDrive MiMei), and
  each time it logged `getSyncInfo2` with a warning that the code has a serious
  efficiency problem and needs refactoring. Nothing shows that this caused the delay.
- **To decide:**
  - Ask the developer for one info-level line per backup with each phase's duration.
  - Whether LifeDrive's 3-minute deadline should change. It is Leither that is slow,
    so this is a question of labelling the failure correctly, not of tolerating it.
    The deadline is shared with `MFSetCid`.

### 2. A normal backup still takes 35–43 s under the write lock

The other four backups took 36 s (22:45), 43 s (23:15), 38 s (23:18) and 35 s
(23:30), measured from `BACKUP-TLOG-DIAG` to `DelVers`; each actually started a few
seconds earlier. Before the update the range was 30–46 s. So the update cut the
logging but not the backup time. The `check=true` verification is still most of
it, so question Q1 of the follow-up draft
(`Leither/cfa532-docs/integrations/lifedrive/LEITHER_DATABASE_BACKUP_COST_2.md`,
not sent) still stands.

### 3. Stale node MACs grow by one version per backup

After each catalog `DelVers`, Leither's garbage collection ran (0.4–1.7 s) and
reported `mimeiGC_STALE_NODEMAC`:

| Time | `staleVers` | `staleRows` |
|---|---|---|
| 23:19:53 | 15 | 19,198 |
| 23:25:29 | 16 | 19,230 |
| 23:31:39 | 17 | 19,230 |

The distribution still shows `205696:19069`: the 11:37 UTC rebuild base. The
developer said GC's "20% guardrail" might defer removing these. Ask whether they
will ever be removed, and whether they slow backups down.

### 4. The WeChat receiver's status reads take 10–13 s each

There were five `file_get_info slow` entries between 23:21:19 and 23:24:08, of
10.5–13.0 s each, with `lock_wait=0s` and `age_at_arrival=0s` (loopback). This is
`committedVersion` in `apps/wechat-ingester/internal/chatarchive/upload.go`, polling
until a WeChat archive file leaves `staged` (back-off of 1 s up to 30 s, hence about
42 s between entries). Four of the five overlap the slow backup in issue 1.

The disk was not saturated. For a catalog user, `file_get_info` reads the in-memory
index, so the time goes somewhere else: getting a session, the staged-upload lookup,
or a Leither call. The cause is not found. On 2026-11-27 the symptom was the same,
but then the disk was at 99%. **Next step:** add per-phase timing to `nativeRead`
and see.

### 5. Leither sync errors, none involving LifeDrive

None of these MiMeis appear in the household state at
`/mnt/6T2/demo/.lifedrive-household/state`.

- `azfF3T4XiXDeF7UhxDxnZKd869V`: `SYNC-EMPTY-EXPECTED-MAC`. The source's version
  record has an empty resMac ("corrupt metadata"), so Leither refused the sync. The
  log's suggested fix is `mimei repair (rebackup)` on the source.
- `WV1Z_fl7vtoFg8sXiJKIyKP_WCm`: `SyncMDB mac mismatch`, retried after resetting its
  backup state.
- `KOALWgarowLZaBv0cpL81QhC5Ei`, `KSy9w60BWR8UIWEhmWtnR8glGCq`,
  `O1y_hsvcKyFykeX6cDei1tR22Cf`, `y5mwyMePPShA5UFJz0v-5TZ-dcq`: "net version newer
  but no other provider found" (`netLast=1 localLast=0`), three times each.

These are for the developer, if they want them.

### 6. Leither wrote 3.28 GB in its first hour

`/proc/<pid>/io` showed 3.28 GB written by 23:41, about 0.9 MB/s averaged over the
hour since start. By 23:45 the rate was 0 KB/s. So the writing happened earlier,
probably start-up work after the update (rebuild, compaction or GC); the info log
does not say. Worth one question to the developer: what does V0.24.87 do in its
first hour, and does it repeat on every restart?

## Not tested

- **A bulk upload on V0.24.87.** No link-sender batch was run, so this morning's
  failure mode (uploads failing while back-to-back backups hold the lock) has not
  been re-checked.
- **Phase timings inside a backup.** The debug log is off.

## For tomorrow

1. LifeDrive's backup cadence: keep the 30 s limit, or move to 2–5 minutes, or one
   backup after a bulk upload. Also the 3-minute `MMBackup` deadline (issue 1).
2. Before sending the follow-up draft, add issues 1, 3 and 6, and the note that
   V0.24.87 did not change backup time.
3. Instrument the 10–13 s WeChat status read (issue 4).
4. Whether to run a controlled bulk upload on gen8 to re-check this morning's
   upload failures.
