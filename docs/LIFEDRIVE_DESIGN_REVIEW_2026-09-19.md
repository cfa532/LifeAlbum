# LifeDrive design and legacy-document review

> Storage update (2026-09-19): [Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md) is authoritative for household storage: the database catalog, per-request transactions with batched backups, migration and client reconciliation. Conflicting file-tree and roll descriptions below are historical.

Date: 2026-09-19. Source checkout: `3aebd08`, including the uncommitted Backup Rolls draft and its two index/reference edits.

The monthly-roll direction addresses the documented whole-root pin cost, but the draft is not yet a complete implementation contract. The main risks are incomplete folder operations, assigning too many queued files to one roll, and losing container ownership across restart or upgrade. The older documentation also contains mutually incompatible architectures presented as current baselines.

Scope: cross-document consistency review of the repository's 58-document set, with deeper inspection of the new design, its storage/security dependencies, and the current identity-service and mobile backup code. Historical observations are treated as dated evidence. This review does not revalidate external platform claims, npm publication, live deployments, or performance measurements. No tests were run. Existing documents and source code were left unchanged.

## Findings in the new design

### R1 — P1: Define operations on folders that span rolls

[Backup Rolls §3.5 and §4](LIFEDRIVE_BACKUP_ROLLS.md#35-retention-trash-revocation-listings) assumes existing union behavior is sufficient. A device's `Photos` folder will normally span several rolls, and a capture-month folder can span several acceptance-month or size-capped rolls.

Today, `resolveBackupOwner` selects `holding[0]`. Folder move/copy, `backup_copy_to_files`, and folder sharing use that single owner. Consequently, a folder can list all its files but copying or sharing it can include only one roll; renaming it can leave the rest at the old path. This limitation already exists where legacy and device containers overlap, and rolls make that overlap routine.

Define a logical-folder contract for move, rename, copy, Copy to Files, sharing, trash and restore. Either operate on the complete union with explicit collision, retry and partial-failure handling, or reject unsupported spanning-folder actions before changing anything. A successful partial copy must not represent the entire displayed folder.

Evidence: [owner resolution](../apps/lifedrive-identity/backup_containers.go), [Copy to Files dispatch](../apps/lifedrive-identity/main.go), [share source selection](../apps/lifedrive-identity/shares.go), and the existing [backup folder UI contract](LIFEDRIVE_UI_SPEC.md#files-and-backup-areas-implemented-2026-09-10).

### R2 — P1: Count accepted reservations in the size cap

[§3.2](LIFEDRIVE_BACKUP_ROLLS.md#32-ownership-chosen-at-accept-time) fixes ownership when an upload is accepted, but [§3.6](LIFEDRIVE_BACKUP_ROLLS.md#36-guard-rail-roll-size-cap) opens the next roll only when the committed listing reaches 1,000 files. During deferred commits or a Leither outage, thousands of accepted files can all be assigned to a roll whose committed listing is still empty. Draining that queue then exceeds the intended cap, recreating the large-tree problem.

Reserve capacity durably at acceptance, counting committed files plus pending distinct targets. Define idempotent retries, failed-job reservations, and monotonically increasing suffixes (`-2`, `-3`, …). Also specify a byte or estimated-block budget: a file-count cap cannot bound the pin cost of large videos. Document an oversized-single-file policy rather than promising a strict latency bound.

Evidence: [acceptance and durable queue](../apps/lifedrive-identity/staged_uploads.go), [commit triggers](../apps/lifedrive-identity/commit_policy.go).

### R3 — P1: Keep roll allocation independent of Leither availability

[§3.1–3.3](LIFEDRIVE_BACKUP_ROLLS.md#31-roll-identity) combines creation on the first accepted upload, storing an owning container at acceptance, existing-path lookup, and committing the parent references. The failure table nevertheless promises that uploads remain queued when creation fails.

The current ingress path deliberately makes no Leither calls. Provisioning, directory lookup, or `MMBackup` inside acceptance would reintroduce the dependency the durable queue removed: the first upload of a month could block or fail because Leither is slow.

Separate a locally persisted roll allocation from eventual MiMei provisioning. Record a stable intended roll key and reservation without requiring a live container; reconcile existing-path ownership and provision in the worker before import. Define how uncertain ownership stays pending, and the order in which ownership is made durable, references are committed, and the original is released.

Evidence: `stagedUpload` and `acceptStagedUpload` in [staged_uploads.go](../apps/lifedrive-identity/staged_uploads.go); `ensureDeviceContainer` in [backup_containers.go](../apps/lifedrive-identity/backup_containers.go).

### R4 — P1: Specify the persistent roll registry and upgrade recovery

[§3.3–3.5 and “No migration”](LIFEDRIVE_BACKUP_ROLLS.md#33-user-root-references) requires multiple containers per device but does not define their persistent representation. Current device state has one `BackupMID` and one `BackupVersions` list. Enumeration and forgetting a device use those fields; reads do not reconstruct the container set from the user-root `containers` key.

Replacing that one MID at rollover is therefore insufficient: old data can remain referenced in Leither while disappearing from service enumeration. Old queued uploads also lack a container field, and current lost-reply reconciliation checks the selected device container and the shared legacy container only.

Define a durable per-roll record with device, month/sequence, MID, allocation/provisioning state, capacity accounting and version history. Cover existing device containers, forgotten devices, accepted uploads with no owner or no `AcceptedAt`, lost commit replies, and crashes between the upload journal, user journal and parent reference commit. Preserve every old container in enumeration and authorization locking. Define rollback compatibility because an older binary's JSON save can discard newly introduced fields.

“No migration” should mean **no file relocation**, while explicitly allowing the required metadata upgrade. Node clock rollback or timezone changes also need a rule so they cannot accidentally reopen a supposedly frozen roll.

Evidence: [device/user state](../apps/lifedrive-identity/state.go), [upload state](../apps/lifedrive-identity/main.go), `backupContainers`, `retainDeviceVersions`, and `convertStagedBatch`.

### R5 — P1: Do not treat an unreadable roll as an absent path

The [unchanged lookup and listing promise](LIFEDRIVE_BACKUP_ROLLS.md#35-retention-trash-revocation-listings) inherits a correctness problem. `folderNames` discards `FilesLs` errors and caches an empty name set. If one roll is unavailable while another contains the folder, `containersHolding` can silently omit the failed roll. A merged listing can then look complete, and a mutation can operate on only the reachable subset.

Separate confirmed absence from unavailable/unauthorized/failed reads. Mark union results incomplete when ownership cannot be established, and defer writes or destructive operations that require complete ownership. Do not assign a duplicate path to the current roll simply because its historical owner could not be read.

Evidence: `folderNames`, `containersHolding`, `listBackupContainers`, and `backupMutationAll` in [backup_containers.go](../apps/lifedrive-identity/backup_containers.go).

### R6 — P1: Retain an explicit large-library limitation or change reconciliation

[§4 and §6](LIFEDRIVE_BACKUP_ROLLS.md#4-what-deliberately-does-not-change) cannot imply that an unchanged client contract makes library growth unrestricted. The union still stops at 10,000 objects. Both mobile backup workers request a complete recursive Backups listing before proceeding and reject `truncated` results. Splitting a 12,000-file library into twelve small rolls does not allow either worker to continue.

The existing [sync compatibility review](LIFEDRIVE_SYNC_COMPATIBILITY.md#required-corrections-to-the-wechat-draft) already identifies this limit. Keep it as an explicit remaining boundary if this release is only a pin-cost mitigation; otherwise design paginated or source-scoped complete reconciliation and include the necessary client work. The proposed 15–25-roll verification should include more than 10,000 total objects and fresh client state.

Per-folder selection also does not make lookup cost independent of roll count: selection currently probes parent listings across all containers, and common device/source folders occur in many rolls. Cache expiry and cold listing need measurement.

Evidence: [union limit](../apps/lifedrive-identity/backup_containers.go), [iOS complete-list requirement](../apps/lifedrive-ios/LifeDrive/Core/AutoSync.swift), [Android backup inventory](../apps/lifedrive-android/app/src/main/java/uk/inoku/lifedrive/platform/BackupWorker.kt), and [Android truncation refusal](../apps/lifedrive-android/app/src/main/java/uk/inoku/lifedrive/core/DriveClient.kt).

### R7 — P2: Clarify freezing, retention and storage reclamation

[§3.1](LIFEDRIVE_BACKUP_ROLLS.md#31-roll-identity) says a frozen roll is committed only for replacement, but §3.5 still permits trash, restore and purge. Those are commits too. A replacement need not be rare for every source, and a delayed backlog must still commit into its allocated historical roll.

Keeping the last ten versions of a frozen roll can retain deleted content indefinitely: after a purge, an older retained version can still reference the bytes, and the roll receives no later versions to age it out. Current version tracking runs after staged-upload commits, not every folder/trash mutation. Distinguish logical deletion, version retention and eventual garbage collection. Define whether frozen rolls have an age-based history policy or an explicit user-controlled reclamation operation; do not silently change retention semantics.

### R8 — P2: Correct the measurement label and qualify projected guarantees

The table in [§1](LIFEDRIVE_BACKUP_ROLLS.md#1-the-cost-being-removed) calls 3m44.5s and 2m26.4s measurements of a 64-file batch. Their cited source, [Leither §5.7](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md#57-improvements-and-open-costs-rechecked-on-v02427), records adding one empty directory and then another to a copied 19,756-block tree. The whole-root cost remains relevant, but the workload attribution is wrong.

The warm/cold estimates in §5 extrapolate from small-tree observations; they are targets for measurement, not upper bounds. Reference growth is approximately twelve per device-year only without size rollover. Likewise, parent references establish discoverability for synchronization, not proof that another node has received a committed roll or its bytes. Keep local commit, configured replication, remote readback and disaster recovery separate, as [Leither §7](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md#7-publication-provision-and-synchronization) already requires.

## Findings across the legacy documents

### D1 — P1: Manual release recovery omits the component being changed

The [release runbook introduction](LIFEDRIVE_NPM_INSTALLER_RELEASE.md#household-feature-branch-packaging) correctly requires four identity-service binaries and support files beside `lifeDrive/`. Its [manual assembly commands](LIFEDRIVE_NPM_INSTALLER_RELEASE.md#71-build-the-release-assets) instead archive only `lifeDrive/` and copy every server shell script, including publisher-only `lifeDrive.sh`.

For this identity-service-only feature, following that recipe would omit the implementation. The current [release workflow](../.github/workflows/lifedrive-release.yml) builds `identity/`, archives both directories and removes `lifeDrive.sh`. Update the executable manual recipe and the corresponding abbreviated AGENTS.md recovery instructions to match that allowlist. No release was attempted in this review.

### D2 — P1: The purported canonical baseline describes a different system

The design, data model, Phase I requirements, server design and interim security documents still present one `lifeDrive` MiMei, one owner, browser-imported keys, `/appDrive`, and no native companion service as the current architecture. Some contain newer additions without withdrawing the earlier normative statements.

Current household operation has per-user authority and Files/Identity/Backups, a native identity service, durable staged ingress, device containers, and a Database-type user-root containing references. The prohibition on **all** Database MiMei therefore conflicts with the already implemented reference root; the direct File-type payload-tree principle can still remain valid. The UIKit-only/no-SwiftUI baseline also conflicts with the iOS guide's SwiftUI screen layout.

Give these documents explicit scope/status and supersession links. Establish a current household architecture/data-model document instead of forcing implementers to assemble it from appended session notes. Keep the legacy single-owner implementation documented as a separate supported or historical mode.

### D3 — P2: “Current” status, security and feature availability disagree

- [Status](LIFEDRIVE_STATUS.md) stops at the September 12 0.7.24 baseline, while its own date has a separate [0.7.25 release record](LIFEDRIVE_RELEASE_0.7.25_2026-09-12.md). The manual says 0.7.35 and checked-out server/manifest metadata says 0.7.37. This establishes documentation drift, not a new live/npm verification.
- [Interim security](LIFEDRIVE_INTERIM_SECURITY.md), old onboarding sections and the public installer README emphasize terminal-issued browser identity files; [household QR login](LIFEDRIVE_QR_LOGIN.md) and the manual describe independent browser keys with seven-day idle expiry. Scope the former to legacy mode. The QR document already separates its legacy body reasonably well.
- The iOS/identity guides and shared-link document still say household anonymous delivery is unsupported, while [Pending deliveries](LIFEDRIVE_PENDING_DELIVERIES.md#household-mode), Android's guide and current native sharing code describe its implementation. Reconcile capability and deployment status separately.
- The [universal-app note](LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md#traps-already-paid-for) tells operators to restart Leither after publication, conflicting with current project release instructions. Mark that historical workaround as superseded.
- Preview, background-transfer and storage-gate descriptions mix different revisions. Current summaries should point to the latest applicable behavior; dated records should preserve what was observed then.

### D4 — P2: Translations and the index still promote the retired JSON object model

The Chinese design/data model requires `object.json`, opaque stable IDs, `payload.bin`, and encrypted object wrappers; English direct-tree documents explicitly reject mandatory object wrappers and use paths as identities. This is a different architecture, not a minor translation lag. The index still describes the English data model as JSON objects and encryption envelopes.

The index's English-authoritative notice is useful but insufficient for readers opening a translated file directly. Add a visible historical/superseded notice with the authoritative replacement to affected translations; translation itself can remain deferred. Correct the index descriptions and index newer specialized/release records consistently.

The general LifeAlbum vision, layered design and business plans remain concept documents. Their encryption, replicas, provenance and digital-person goals should remain future product requirements, not evidence of capabilities delivered by today's LifeDrive or by rolls.

## Documentation disposition

This inventory records the role of every document in the reviewed set. “Historical” means preserve evidence and link forward, not delete or rewrite the old result. “Refresh” means its current-facing claims need reconciliation; it does not imply every section is obsolete.

| Document(s) | Disposition |
|---|---|
| `docs/LIFEDRIVE_BACKUP_ROLLS.md` | New proposal; resolve R1–R8 and retain not-implemented status. |
| `docs/LIFEDRIVE_BACKUP_STORAGE_PLAN.md` | Closest current backup implementation reference; add rolls as the next stage, preserving measured dates. |
| [LEITHER_AND_MIMEI.md](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md) | Technical evidence; preserve version-specific results and distinguish general advice from current application behavior. |
| `docs/LIFEDRIVE_DESIGN.md` | Refresh/scope single-owner baseline. |
| `docs/LIFEDRIVE_DATA_MODEL.md` | Refresh topology, ownership, paths and staged/committed state contract. |
| `docs/LIFEDRIVE_PHASE1.md` | Separate original goals from implemented household/mobile behavior. |
| `docs/LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md` | Reconcile numbered requirements with household authority, staged ingress and current capabilities. |
| `docs/LIFEDRIVE_SERVER_APP.md` | Scope MApp responsibilities separately from native identity service; retire blanket no-companion rule. |
| `docs/LIFEDRIVE_INTERIM_SECURITY.md` | Legacy security baseline plus future design; replace current-household claims. |
| `docs/LIFEDRIVE_HOUSEHOLD_USERS.md` | Retain household authority model; refresh storage topology and dated acceptance links. |
| `docs/LIFEDRIVE_STORAGE_AREAS.md` | Preserve dated evolution; link current topology and retention to the backup plan. |
| `docs/LIFEDRIVE_UI_SPEC.md` | Reconcile legacy navigation/onboarding with current app and spanning-folder semantics. |
| `docs/LIFEDRIVE_VISUAL_DESIGN.md` | Original visual direction; distinguish intended brand/navigation from current mobile UI. |
| `docs/LIFEDRIVE_REACHING_A_NODE.md` | Direct-routing reference; consolidate conflicting historical deployment follow-ups. |
| `docs/LIFEDRIVE_NODE_ID_GATEWAY.md` | Legacy gateway design/evidence; direct clients are superseded by Reaching a Node. |
| `docs/LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md` | Preserve app identity/deployment lessons; supersede old client routing and restart guidance. |
| `docs/LIFEDRIVE_QR_LOGIN.md` | Current household flow followed by clearly separated legacy protocol; date release claims. |
| `docs/LIFEDRIVE_SHARED_LINKS.md` | Keep URL semantics; refresh household upload-link availability and release snapshot. |
| `docs/LIFEDRIVE_PENDING_DELIVERIES.md` | Current native delivery design; reconcile its capabilities into guides. |
| `docs/LIFEDRIVE_ACCOUNT_AND_TWEET_BINDING.md` | Correctly marked deferred; not current onboarding or a roll dependency. |
| `docs/LIFEDRIVE_SYNC_COMPATIBILITY.md` | Historical review; retain consent, source identity and incomplete-list safeguards. |
| `docs/LIFEDRIVE_WECHAT_SYNC.md` | Closed discovery; do not revive removed integration from older plans. |
| `docs/LIFEDRIVE_IOS_FILES_PROVIDER.md` | Keep provider contract and dated evidence; link current separate-area behavior. |
| `docs/LIFEDRIVE_USER_MANUAL.md` | Useful household operating guide; refresh version and align installation terminology. |
| `docs/LIFEDRIVE_NPM_INSTALLER_RELEASE.md` | Repair manual packaging and legacy verification steps (D1). |
| `docs/LIFEDRIVE_STATUS.md` | Refresh current source/deployment matrix without inventing new verification. |
| `docs/README.md` | Correct summaries, precedence and missing links (D2–D4). |
| `docs/GENERAL_DESIGN.md`, `docs/BUSINESS_PLAN.md`, `docs/LAYERED_DESIGN.md` | Conceptual LifeAlbum direction; separate future promises from current LifeDrive capabilities. |
| `docs/LIFEDRIVE_RELEASE_2026-09-10.md`, `docs/LIFEDRIVE_RELEASE_2026-09-11.md`, `docs/LIFEDRIVE_RELEASE_2026-09-12.md`, `docs/LIFEDRIVE_RELEASE_0.7.25_2026-09-12.md` | Historical release receipts; retain hashes, versions and explicit limitations. |
| `docs/LIFEDRIVE_SESSION_2026-09-08.md`, `docs/LIFEDRIVE_SESSION_2026-09-09.md` | Historical diagnoses and implementation evidence. |
| `docs/LIFEDRIVE_IOS_SETTINGS_VERIFICATION_2026-09-09.md`, `docs/LIFEDRIVE_VIDEO_POSTERS_2026-09-09.md` | Historical UI/media evidence; not present-day acceptance claims. |
| `docs/LIFEDRIVE_SYNC_BROWSER_SIMULATOR_2026-09-10.md`, `docs/LIFEDRIVE_PREVIEW_FIX_2026-09-12.md` | Historical simulator coverage and explicit remaining limits. |
| `docs/zh-CN/LIFEDRIVE_DESIGN.md`, `docs/zh-CN/LIFEDRIVE_DATA_MODEL.md` | Superseded JSON-object architecture; add local notice. |
| `docs/zh-CN/LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md`, `docs/zh-CN/LIFEDRIVE_PHASE1.md`, `docs/zh-CN/LIFEDRIVE_UI_SPEC.md` | Historical partner translations; link authoritative current contracts. |
| [LEITHER_AND_MIMEI.md](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/zh-CN/LEITHER_AND_MIMEI.md) | Older technical translation; English has newer runtime/pin findings. |
| [LIFEDRIVE_LEITHER_AUTH_REVIEW.md](https://github.com/cfa532/Leither/blob/main/cfa532-docs/integrations/lifedrive/KEY_AUTH_REVIEW.zh-CN.md) | Legacy native-key decision record; not household browser authorization. |
| `docs/zh-CN/GENERAL_DESIGN.md`, `docs/zh-CN/BUSINESS_PLAN.md` | Partner concept documents; preserve conceptual scope. |
| `apps/lifedrive-identity/README.md` | Refresh accumulated storage, sharing and sync statements against current code. |
| `apps/lifedrive-ios/README.md` | Refresh introductory sharing and older transfer claims; retain current screen/source guidance. |
| `apps/lifedrive-android/README.md` | Current Android source guide; retain explicit device/store-validation boundaries. |
| `apps/lifedrive-server/README.md` | Reconcile conflicting staging/commit and deployment descriptions; label legacy mode. |
| `apps/lifedrive-server/PUBLIC_RELEASE_README.md` | Distinguish legacy key setup from household setup and current requirements. |
| `apps/inoku-registry-server/README.md` | Specialized registry/operator reference; not a required household roll dependency. |
| `apps/lifedrive-ios/Tests/README.md` | Diagnostic instructions; existing test authorization requirement remains. |
| `design-qa.md` | Historical visual check; eight-hour session copy is superseded. |
| `AGENTS.md` | Active workflow constraints; align abbreviated manual release payload with D1. |

## Recommended next revision

Keep the monthly partitioning, per-device ownership, direct user-root references and preservation of existing bytes. Add the allocation/registry state machine, complete logical-folder semantics and explicit capacity/large-library boundaries before implementation. Extend the proposed staging scenarios with queued rollover during a Leither outage, restart/lost-reply recovery, concurrent allocation and revocation, partial roll unavailability, spanning-folder operations, frozen-roll purge, and over-10,000-object reconciliation. These are proposed verification scenarios, not tests performed by this review.

Then reconcile the current architecture/data-model/security summaries and release recipe, with supersession links from legacy documents. Historical evidence and speculative LifeAlbum plans should keep their own dates and scope.


## Implementation follow-up (2026-09-19)

After this review, the user requested a complete content reset and implementation.
The [revised roll design](LIFEDRIVE_BACKUP_ROLLS.md) records the resulting source
contract and MiniPC deployment. R1–R5 gained complete folder handling, durable
reservations/registry, worker-only provisioning and fail-closed ownership
lookups. R7 uses actual numbered history after all mutation types and separates
logical deletion from physical reclamation. R8's measurement label is corrected.
R6 remains an explicit 10,000-object complete-inventory boundary; this change does
not modify mobile pagination. The D-series documentation findings remain a
separate reconciliation backlog, not changes silently applied to historical
records. The user also clarified that scheduled commits should disappear once
the Leither bug is fixed; continuous commit mode is provided for that transition.
