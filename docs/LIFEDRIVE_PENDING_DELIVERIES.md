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

Names keep the suffix `linkTargetName` gave them. That suffix exists so a public
write path can never land on a name the owner already uses, and accepting is not
the moment to give that protection up; the owner can rename afterwards like any
other file.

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

`link_upload_complete` answers `held_for_owner: true`, and both clients say the
file is waiting to be accepted rather than that it was stored. Telling a sender
their file is in the drive when it is not would be untrue, and they would have
no way to find out otherwise.

A delivery still counts against the link when it lands, not when it is accepted.
Refunding a rejected file would let a sender the owner is refusing retry
indefinitely.
