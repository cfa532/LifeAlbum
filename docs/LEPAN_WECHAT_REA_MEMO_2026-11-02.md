# REA assessment for LePan WeChat backup

Date: November 2, 2026

Audience: LePan product and engineering

Status: Research memo; current WeChat compatibility remains unverified

## Recommendation

Use [REA](https://github.com/morluto/rea) to investigate WeChat key handling and maintain an extraction method as WeChat changes. Its native analysis and Frida integration are relevant to this work, but the reviewed documentation provides generic tools rather than a documented WeChat key extractor. LePan still needs a reliable local helper that obtains and validates the keys for the supported WeChat build.

The immediate opportunity is to reproduce the extraction method already recorded in this repository, then use REA to investigate any compatibility gap. The existing prototype means this work can build on a prior result rather than begin with an unknown database format.

## Existing project findings

The [WeChat ingester design](LIFEDRIVE_WECHAT_INGESTER.md#1-what-is-proven-prototype) records successful key extraction and chat recovery on macOS Sequoia with WeChat 4.1.13/4.1.15: 218 conversations and approximately 209,000 messages. These are historical project results, not a fresh verification against the currently installed application.

The documented extraction helper is `wxkey`. The recorded method uses a re-signed shadow WeChat and a breakpoint in password-based key derivation, with a macOS System Integrity Protection change as a prerequisite. That prerequisite describes the recorded method; it does not establish a requirement for every possible extraction method.

The current implementation establishes three useful boundaries:

- **Database keys are mapped separately.** [`LoadKeyMap`](../apps/wechat-ingester/internal/wechat/extract.go) accepts 32-byte keys indexed by each database's 16-byte salt. The extraction path selects the matching key before decrypting each database. A single account-wide raw database key is not the current extraction contract.
- **Automatic acquisition remains unfinished.** [`Chatlog.Key`](../apps/wechat-ingester/internal/key/chatlog.go) still returns an unfinished-integration error. The README describes `wxkey`, while this older wrapper still names `chatlog`. The manual key-map path and automatic acquisition path are at different stages.
- **Image decoding is a separate task.** The [ingester README](../apps/wechat-ingester/README.md#attachment-backup-to-lepan-the-point-of-the-archive) identifies keyed image decoding as remaining work. Recovering database keys alone does not complete attachment backup.

The per-database map does not establish whether WeChat derives those keys from a reusable account secret. That relationship would require further investigation of the exact application build.

## How REA can help

| Capability | Application to LePan | Boundary |
| --- | --- | --- |
| Native analysis with Ghidra, Hopper, IDA or Kuna | Locate database-opening code and trace key handling through calls, references and pseudocode. | Static analysis explains code paths; it does not demonstrate the value of a live account's key. |
| Frida instrumentation | Attach to or launch a selected process and run custom instrumentation where key material is used. | We must identify the relevant functions and develop the WeChat-specific script. Process access must work on the target host. |
| Evidence records | Associate observations with the analyzed artifact and retain limitations for later comparison. | Captured output may contain secrets if an instrumentation script emits them. |

The [native investigation guide](https://github.com/morluto/rea/blob/main/docs/native-investigation.md) documents function discovery, decompilation and references. The [Frida guide](https://github.com/morluto/rea/blob/main/docs/frida-instrumentation.md) documents process discovery, attach and spawn sessions, custom scripts and retained observations. Runtime instrumentation is the capability most directly relevant to obtaining key material.

REA's documented SQLite inspection is useful after decryption; its [SQLite snapshot guide](https://github.com/morluto/rea/blob/main/docs/sqlite-databases.md) does not describe recovery of SQLCipher keys.

## Limits that affect the product

REA's documentation does not establish successful WeChat extraction on our target build or a method that avoids macOS process-access restrictions. Installing REA alone would not prove either outcome. Relevant capabilities on repository `main` must also be checked against the installed release and available analysis tools.

For the desktop approach, acquisition belongs on the user's computer where WeChat runs. A LePan node holding copied encrypted databases does not thereby gain access to the source process's keys. Android, iOS and desktop backup-container formats require their own evidence; the desktop prototype does not establish support for them.

Candidate-key validation also needs explicit treatment. The current [`DecryptToFile`](../apps/wechat-ingester/internal/db/sqlcipher.go) decrypts pages without verifying their HMACs and leaves structural validation to the SQLite reader. Merely producing an output file is insufficient evidence of a correct key. A reliable acquisition path should validate candidates with authenticated page checks or a compatible SQLCipher reader before accepting them.

## Next investigation

1. Record the exact WeChat version, operating system and architecture to support first. Reproduce the documented local extraction method on that build.
2. If acquisition fails, use REA's native analysis to identify the relevant key-handling path, then focused runtime instrumentation to determine what changed.
3. Validate each recovered key against a consistent copied database snapshot, including pending database state where applicable. Keep raw keys out of chat, source control and general research logs.
4. Connect the verified acquisition helper to the existing salt-to-key extraction path, preserving database-level identity and clear compatibility errors.
5. Investigate image keys and attachment decoding separately, then continue the LePan upload integration.

Keep REA in the engineering investigation workflow and use a small, version-aware helper for the user-facing acquisition step. This memo supports that direction; it does not establish a completed backup feature or current-build extraction success.
