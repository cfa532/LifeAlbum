# Household sync and social-app adapter compatibility

> Historical compatibility review. The WeChat adapter was removed on 2026-09-10
> after physical-device verification. WeChat implementation targets and section
> references below are superseded by the [closed discovery record](LIFEDRIVE_WECHAT_SYNC.md).
> The shared Photos/Files identity, consent and transfer rules remain applicable.


Date: 2026-09-09.
Implementation branch: `codex/ios-sync-download`.
WeChat design branch: `wechat-sync-plan`.

The base model is compatible with multiple users on one household node and
multiple devices for each user. Sync is an additive copy into the authenticated
user's private drive. Each device supplies its own identity and grants its own
source consent. It is not a shared household folder or a two-way filesystem
mirror. This document records the integration contract and the remaining gaps;
it does not claim the WeChat, LINE or other social-app adapters are implemented
or production-validated.

## Review basis

`docs/LIFEDRIVE_WECHAT_SYNC.md` is the user-designated reference for the shared
data structure. Read that design together with this integration contract when
adding sources; do not create an independent social-app storage convention.
The user clarified that iOS Photos and Files are separate app-level sources,
each a sibling of WeChat, LINE and future sources, matching section 4.4.

Reviewed the working draft `docs/LIFEDRIVE_WECHAT_SYNC.md` in the
`wechat-sync-plan` checkout while its branch pointed at `60f2029`. The draft was
untracked at review time, so `git show wechat-sync-plan:<path>` would not include
it. Reviewed draft SHA-256:
`f7ac7c8a75315ab2f6453167d2e062337d4fb26aef96d1975e0f1a5fb57d5e5a`.
This reread includes section 4.4's explicit source-tree contract and future
`LINE` sibling, as well as section 4.6's household topology.
The other branch's files were not edited or included in this branch.

Its description of the sync base as uncommitted `storage_set_limit` work is
stale: the base was committed as `60f2029` on `codex/ios-sync-download`.
The common architecture is already described in the
[household design](LIFEDRIVE_HOUSEHOLD_USERS.md) and
[identity-service guide](../apps/lifedrive-identity/README.md).

## Shared ownership and source contract

| Scope | Rule |
|---|---|
| Node | Resolves the household's service; never identifies the user by itself. |
| User + drive | The service derives authority and private drive from the signed, active device. A client cannot choose another user's drive. |
| Device | Each enrollment has its own key, consent, local queue and checkpoint state. Other devices of that user can browse the saved copies. |
| Source | Include `source_type`, optional `source_account_id`, and a persistent `source_instance_id` beneath the account/device scope. |
| Item | Distinguish logical item identity and version from content checksum. A checksum alone does not identify its origin. |

The full source scope is
`(node_id, app_id, user_id, drive_mid, device_id, source_type, source_account_id?, source_instance_id)`.
Do not fabricate a WeChat account ID. If the provider exposes none, keep it
absent and explain that a user-selected folder may contain files from more than
one WeChat account. Detecting account switches or proving complete chat coverage
is not a capability of the existing folder adapter.

The current iOS preference key already includes account, drive and device. Its
photo receipts include asset/resource identity; folder receipts include a folder
UUID and relative path. A WeChat adapter must extend that scope, not replace it
with node-only, username-only, bookmark-byte or content-hash-only keys.

Consent for Photos does not authorize WeChat. Selecting a folder does not enable
a disabled source. Replacing account identity drains the old worker, dismisses
old source controls, and rejects late permission/picker results. Removing a
source stops new copies; it never removes node copies. Revoking a device stops
all its sources after an already-running operation has finished.

## Storage layout

Treat the persisted device destination as opaque. Never reconstruct it from
`UIDevice.current.name`, a username, a WeChat nickname, or a hardcoded new root.

```text
<authenticated user's private drive>/
  <persisted device sync destination>/
    Photos/...
    Files/<folder instance>/...
    WeChat/<source instance>/...       # adapter integration target
    LINE/<source instance>/...         # future adapter
    <Other app>/<source instance>/...  # future adapters
```

Existing `Phone sync <id>` folders remain unchanged. New device destinations
are derived from the account/enrollment scope; changing the display label does
not change them. Settings identifies the user, this device, node and exact path.
A second device creates its own destination within the same personal drive.
Another household user has a different private drive entirely.

Photos and Files each own a top-level source directory, just like WeChat and
LINE. There is no shared `iOS` parent for new copies. `AutoSync.destination`
remains the shared device root; `photosDestination` and `filesDestination`
are the separately displayed and consented paths. The existing `photos` and
`files` consent fields and `photo:` and `file:` receipt namespaces stay separate.
Old receipts continue pointing at verified copies in either the original
`Photos`/`Files` locations or the intermediate `iOS/Photos` and `iOS/Files`
locations, so upgrading does not move or duplicate existing backups. Missing
or changed items land in the top-level source directory; settings explains
when earlier copies remain under `iOS`.

The WeChat draft's `WeChat/<subfolders>` path needs a source-instance component
before allowing multiple selections or replacement selections. A folder UUID
must survive renewed bookmark bytes and explicit reauthorization of that same
source. Removing it and adding a different source creates a new UUID. Do not
merge two devices or two users merely because their bytes match.

### Mapping to the WeChat reference

| Reference | Shared data-structure decision |
|---|---|
| Section 4.1: source identity | Retain `source_type`, optional account ID and persistent bookmark/source UUID within the existing user/device scope. |
| Section 4.4: source-owned subtrees | Photos, Files, WeChat and LINE each own a sibling subtree. Photos and Files retain distinct `photo:` and `file:` receipt namespaces and independent consent. |
| Section 4.4: filesystem archive | Preserve folders and content-suffixed filenames without introducing JSON sidecars. Keep separate origin entries when reusing identical content. |
| Section 4.6: household topology | Keep each user's private drive and each device's root distinct; do not merge sources across devices automatically. |

The corrections below are integration requirements against that reference,
particularly its digest-only receipts and preference-migration assumption.
They preserve the reference's source-owned filesystem layout while avoiding
loss of origin records or existing consent state.

## Future LINE and other social-app sources

The user confirmed LINE and other social apps as future sync sources. Add each
as a sibling beneath the persisted device destination, following the same
ownership, consent and source-instance contract as WeChat. Keep a stable
internal source type (for example, `wechat` or `line`) separate from its display
name and directory label. Renaming or translating a label must not create a new
source or move existing backups.

Each adapter discovers only content available through an authorized platform
API, export or user-selected folder, and supplies logical item identity,
version information and staged bytes to the shared transfer flow. Reuse the
existing household authentication and upload operations. Adding a social app
does not require a separate node identity, private drive or upload protocol.
Availability and coverage must be verified for each provider; a folder copy
must not be presented as a full chat-history backup.

Persist consent, source instances, checkpoints and errors independently for
each source. New sources default to disabled when upgrading existing settings;
Photos, folder or WeChat consent never enables LINE or another app. One blocked
provider must not prevent other enabled sources from progressing. Removing a
source stops future copies while preserving its node files. Retain separate
origins when identical content appears in different apps.

The client now defines implemented sources in `Core/SyncSource.swift`, with
stable IDs, directory names and receipt prefixes independent of display labels.
`AutoSync` dispatches separate Photos and Files handlers through the shared
transfer worker and tracks each source's progress, failure and successful scan
independently. `AutoSyncView` uses that same source type for consent selection,
destination rows and per-source status. Future adapters must extend source
definitions, explicit consent decoding and discovery dispatch together; adding
a directory name alone does not implement an integration.

The existing `photos`/`files` consent fields and receipt keys remain unchanged.
`sourceLastCompleted` adds a dictionary keyed by source ID to the same scoped
preferences; an absent dictionary decodes empty. A successful Photos scan
advances its timestamp even if Files fails, and vice versa. A canceled or failed
scan does not advance its timestamp. No per-source timestamp is inferred from
the old global value, and Files awaiting selection is not marked complete.
An older binary can still decode the record but can drop this additive
dictionary when saving; after upgrading again, source dates remain unknown
until verified by a completed scan. Runtime progress and errors are currently
session state, cleared on identity change or relaunch. Durable provider-specific
recovery state remains work for the social adapters.

This is a shared client source model, not a completed generic adapter framework
or node-side source registry. Expose controls only for working integrations;
WeChat, LINE and other social adapters remain future work.

## Required corrections to the WeChat draft

1. **Migrate preferences explicitly.** Swift's synthesized `Codable` decoder
   does not fill absent nonoptional fields from property defaults. This branch
   supplies an explicit decoder using `decodeIfPresent` for optional/additive
   settings. Add WeChat coding keys and decode its consent as false when absent,
   preserving the existing folder destination, receipts and consent. A schema
   extension also needs an explicit downgrade policy; older encoders can drop
   unknown fields. Do not describe adding two stored fields as migration-free.

2. **Separate content deduplication from origin records.** A key of
   `wechat:<instance>:<sha256>` alone collapses identical attachments from
   different chats/paths and loses later origins. Retain logical source/path
   records even when content bytes are reused. With the draft's no-sidecar
   constraint, preserve separate filesystem entries and reuse a confirmed node
   copy through `object_copy` where possible. Eliminating those entries while
   retaining provenance would require a durable origin index and a separate
   metadata design. A local-only receipt cannot preserve provenance after
   reinstall. Do not promise exact physical storage savings without verifying
   the node's content-addressing/chunking behavior.

3. **Do not trust size alone for unchanged content.** Same-size edits exist.
   Size and modification time can be an optimization hint, but without a
   trustworthy provider revision they need periodic full verification and
   explicit status about what has been verified. If modification times are
   unreliable, hash the content; silently downgrading to size-only matching
   must not count as a verified unchanged item. A move/relink is detected
   after content verification, not inferred solely from the filename.

4. **Use complete discovery for reconciliation.** The existing node listing
   can be truncated at 10,000 entries. This branch refuses a known incomplete
   listing for auto sync rather than interpreting missing entries as deleted.
   Large-library support requires pagination or source-scoped complete listing
   with explicit truncation handling. Content-derived names alone do not make
   the current whole-drive scan scalable or provide a durable commit index.

5. **Qualify the platform claims.** Whether the installed WeChat version exposes
   a selectable Files folder, which files it exposes, and how it handles cache
   clearing or relinking remain physical-device verification items. The app
   can only copy what the user explicitly selects and the provider permits.
   An empty enumeration proves no visible files, not a complete WeChat backup;
   permission/provider failures must not be reported as an empty success.

6. **Make source status independently actionable.** An adapter failure should
   not suppress other enabled sources. Keep consent, last verification, blocked
   permission and retry state per source. A global Wi-Fi policy and shared
   sequential transfer worker are compatible; “per-source pause is later” must
   not mean the initial WeChat source lacks its own working off control.

## Household fixes on this branch

Previously the identity service released its global state lock around the
runtime call. Leither serializing individual commits does not serialize the
full shared staging-tree edit, flush, commit and rollback sequence. Two devices
writing one drive could therefore race. A phone-side queue cannot prevent this.

The service now queues mutations and upload operations per drive. The global
state lock is released while waiting and performing the runtime call, allowing
other drives and immutable reads to proceed. Request authority is checked again
after acquiring the drive queue. Duplicate chunks for one upload cannot both
validate the same acknowledged offset in parallel. Upload records remain bound
to user and device; pending admissions count toward the node's existing limit,
and expiry cleanup skips an upload currently performing an operation.

Device revocation, user suspension and recovery acquire the same affected-drive
queue. Their acknowledgements follow previously running writes, and queued
writes recheck access before proceeding. The runtime receives a snapshot of
user authority fields rather than mutable journal state.

These are shared transfer guarantees, not WeChat-specific server operations.
The WeChat adapter can continue using `folder_create`, `object_copy` and
`upload_*`; deploy the service fixes before relying on simultaneous device
writes. Raw legacy/MApp writers bypassing the household service are outside this
queue. The household service remains a single process and relies on the
existing isolated-upstream security boundary.

## Boundaries and verification

- The middle Synced tab browses source directories in the current user's drive
  independently of local consent and receipts. It includes other device roots
  following `Phone sync <id>`, this device's saved root, and legacy iOS source
  folders. Future app directories are browsable when present without enabling
  an unimplemented adapter. Renamed roots outside that convention remain
  accessible in Files; no node-side source registry is implied.
- Photos/folder sync is foreground-only additive backup; WeChat remains a plan,
  and LINE and other social-app adapters are future work.
- Cross-device merging, a central sync-source registry and durable commit
  idempotency/change cursors are not implemented.
- Upload resumption after a failed chunk remains future client work; current
  uploads abort and retry rather than using `upload_status` to resume.
- Quota is still repository-wide, not per user. Multiple libraries compete for
  that capacity. The node operator is trusted with local storage; household
  membership administration is not an application grant to another user's files.
- One iOS app instance holds one active paired identity. Multiple devices for
  that identity are supported; simultaneous multiple accounts in one app are
  outside this implementation.
- Compile/static checks cover the changed source. No multi-device concurrency,
  revocation, migration or WeChat-provider runtime tests were run in this turn.
  The earlier simulator video-download check does not validate these changes.
- No service deployment, node restart, npm release or new simulator install is
  part of this compatibility review.

Before claiming whole-household readiness, verify with two users and two devices
per user: concurrent folder/upload commits, identical filenames in separate
sources, duplicate/retried chunks, access denial across users, revocation during
an upload, account switching while a picker is open, settings migration with
existing consent, bookmark reauthorization, and a truncated/large listing.
