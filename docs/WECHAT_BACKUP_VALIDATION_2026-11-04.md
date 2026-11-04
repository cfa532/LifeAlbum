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

- Develop encrypted attachment capture; the verified flow covers chat text.
- Develop and test the Windows workflow before advertising Windows support.
- Resolve the previously recorded, unrelated repository-wide localization
  source gaps separately. Native builds passed and this feature's translations
  are present in all four supported languages.

See [the user manual](LEPAN_WECHAT_BACKUP_USER_MANUAL.md) for setup and daily
operation steps.
