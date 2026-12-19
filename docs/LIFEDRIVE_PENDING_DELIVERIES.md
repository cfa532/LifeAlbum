# Confirming what an anonymous sender delivered

Status: built. `pending_list`, `pending_accept` and `pending_reject` in
`apps/lifedrive-server/pending_entries.go`; the owner's side is the "Waiting for
you" panel in the web client's Transfers view and the Waiting tab in
`apps/lifedrive-ios`.

## Why

An upload link is the one write path LifeDrive opens to somebody with no device
key. Until now a delivery landed straight in the folder the owner named when
they published the link, which means handing the link to one person put whatever
they chose to send into the household's drive with nobody having agreed to it.

The link already limits how many files and how large, and it always requires a
password. None of that is consent to a particular file. This adds the step that
is: the owner sees what arrived and keeps or discards it.

This was deliberately deferred until QR login was real, and it applies only to
anonymous deliveries. An authenticated session -- a phone, or a browser signed in
by scanning -- uploads straight into the drive as before.

## Where a delivery waits

A reserved root in the drive, `/.lifedrive-pending`, with one directory per link
token:

```text
/.lifedrive-pending/<share token>/<name as delivered>
```

It is the same tree, committed the same way, and `reservedRootName` hides it from
`drive_list` and refuses it as a path everywhere else -- exactly as
`/.lifedrive-trash` already worked. Nothing else in the MApp had to learn about
it, and no second registry has to be kept in step: the token is in the path, so a
delivery carries the record of the link that admitted it.

In the legacy holding tree, names keep the suffix `linkTargetName` gave them. That
suffix exists so a public write path can never land on a name the owner already uses,
and accepting is not the moment to give that protection up; the owner can rename
afterwards like any other file. Household drives (the catalog) do not do this: the
held path carries a suffix only to stay unique while it waits, the delivery records the
sender's own name, and keeping it files that name, numbered `<name> (2)<ext>` only when
the folder already has it. A delivery held before the original name was recorded has
only its suffixed name.

## What the entries do

- **`pending_list`** (owner) reports every waiting file with the folder its link
  named. That folder is empty when the link has since been revoked or expired.
- **`pending_accept`** (owner) moves one file into that folder and commits.
  `destination_parent` overrides it, which is the only way to accept a delivery
  whose link is gone -- otherwise the entry fails with
  `lifedrive.pending.destination_unknown` and the client asks the owner where it
  should go.
- **`pending_reject`** (owner) deletes it outright rather than trashing it. The
  trash is for things the owner once had; this is a thing the owner has just
  declined to have, and putting it in the drive in order to delete it later is
  the outcome the step exists to avoid.

The path a client sends is validated to three segments under the holding root
with a valid token in the middle, so these entries cannot be turned into a way
to move or delete anything else.

## What the sender is told

On a catalog-backed household node the browser groups one selection into a
batch. Each `link_upload_complete` returns `storage_state: "staged"` once the
node has saved the complete file and its receipt. After the last receipt the
browser signals the end of the batch. The sender dismisses a dialog confirming
receipt and can close the page while the node finishes processing. The owner
sees each file after conversion and the usual approval step still applies.

Older clients and drives using the legacy storage path finish each file in
the request. A response with `held_for_owner: true` means the file is waiting
for approval.

A delivery counts against the link when the node acknowledges receipt.
Refunding a rejected file would let a sender the owner is refusing retry
indefinitely.

## Approving automatically, and approving everything waiting

Two conveniences sit on top of the same accept step; neither changes who may write.

- **Approve all.** The clients keep every waiting delivery whose link still names a
  folder by calling `pending_accept` for each in turn (the node commits each move
  separately). A delivery whose link is gone, or one the node refuses, stays waiting
  so the owner can still choose a folder for it or discard it. No new entry exists.
- **Approve files automatically.** An upload link may be created with
  `auto_approve: "1"` (household mode, `shares.go`). Once the node holds the file
  it runs the same accept into the link's folder if the link is still active.
  The file is held and recorded first, so
  if keeping it fails it simply stays waiting like any other delivery. The choice is
  per link and off by default: it removes the owner's review, so anyone with the link
  and password can add files to that folder within the link's size and count limits.
  The clients say so when it is switched on. It cannot be changed after the link is
  created; make a new link instead.

## A folder sent over an upload link

The browser upload page can send a whole chosen folder. It sends each file on its own
transfer, with `dir`, the folder the file sat in relative to the one the sender chose,
on `link_upload_begin` (the MApp forwards it to the identity service). The service
validates `dir` as at most 16 ordinary names (`cleanRelativeDir`), so nothing can reach
above the link's folder, and records it on the held delivery with the sender's own file
name. The owner's list shows `dir/name`. Keeping the delivery rebuilds that folder under
the link's folder and files the original name there, numbered if it already exists, so
structure survives and an auto-approved link produces the same tree. Only drives on the
catalog (household nodes) keep the folder; the legacy holding tree files such a file flat.
A folder that would use more of the link than it has left is refused whole by the page.

## Household mode

A household drive is private to its user, so the MApp entries above cannot
write deliveries into it: they wrote with an application session granted on a
node-wide drive. In household mode the identity service owns the whole path,
in `apps/lifedrive-identity/link_uploads.go`, with the same rules:

- `share_create` with kind `upload` records a link for a committed Files folder
  (the root included). A password and a per-file size limit up to 20 GiB are
  required. Nothing is published; `share_list` and `share_revoke` include it.
  The request dialog defaults to 10 files and 100 MB per file.
- A visitor opens the link through `share_open`, which returns its limits
  without counting an opening. The public MApp entries `link_upload_begin`,
  `_write`, `_complete`, `_abort` and `_batch` each forward the
  token, the visitor's receipt, the password digest and the transfer fields to
  the service over the loopback `HouseholdLinkUpload` call. The service checks
  the link on every call. For a catalog-backed drive it writes and syncs each
  chunk to a private local staging file. Existing scratch MiMei transfers finish in
  their original storage.
- Catalog deliveries use unique internal paths under `/.lifedrive-pending/<token>/`.
  The owner sees the original name. Keeping a file into a folder that already
  has that name numbers the new file.
- `pending_list`, `pending_accept` and `pending_reject` arrive signed from the
  owner's devices and are served natively under the per-drive gate. A revoked or
  expired link leaves its deliveries with no destination, and accepting one then
  needs `destination_parent`.
- A delivery left unkept for 30 days is discarded, exactly as Discard would.
  Leither's listings carry no file times, so the service records each arrival in
  its state; `pending_list` reports `discard_at` and both clients show the date.
- A transfer idle for 24 hours releases its staging object. Transfers in
  progress are saved in the service state, and a restart keeps them. The next
  `link_upload_begin` for the same file key checks the staged size and answers
  `next_offset`. Cleanup runs every minute. At most 16 transfers can be
  active at once. Under pressure an idle transfer can lose its slot sooner.

### Queued receiver uploads

The browser, MApp and identity service must all support batches. File bytes
go directly to the receiving node. The browser sends a random `batch_id` on
begin and completion. The service binds it to the link and browser. Each
complete file leaves the active transfer slots when the node saves its queue
entry and quota charge together. Retrying a lost reply reuses that receipt.

The browser sends `link_upload_batch` with `finish` after all rows have succeeded
or the sender has explicitly removed the remaining rows. While waiting it sends
`active` or `paused` once a minute. Paused batches and batches awaiting a retry
keep their files on disk. If the tab disappears or the finish message is lost,
after 15 minutes without activity the worker can process fully received files.
Partial transfers remain resumable.

One worker imports queued link files into IPFS in receipt order. A second
upload can start immediately. An import already running finishes, then the
worker gives active transfers priority before starting the next file. Paused
batches allow other finished batches to proceed. The queue survives service
restarts and failed imports retry after a minute. The node retains each
original until a verified catalog backup includes its delivery. Let the queue
drain before downgrading to an identity service without batch support.

The identity configuration can set `link_upload_spool` to an existing absolute
directory on a separate local volume. Provision a private directory accessible
to the identity and Leither service accounts, with room for all active and
queued batches. The default is `state_dir/incoming`. A transfer keeps the
directory it started in, so keep that volume mounted until its uploads finish
or expire.

See the [gen8 staging runbook](LEPAN_AFTER_RELEASE_RUNBOOK.md#11a-public-upload-staging-on-gen8)
for the ext4 mount, ownership and systemd dependency used on that node.
