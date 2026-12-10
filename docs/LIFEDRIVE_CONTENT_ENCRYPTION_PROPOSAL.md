# LifeDrive content encryption: design proposal

**Status:** Proposal. Nothing is implemented. The decisions it needs are the owner's and
are listed in [section 15](#15-open-decisions); the rest of the text says where an
answer changes the design.
**Date:** 2026-12-04; updated 2026-12-05 with the cost breakdown (section 14), where
file keys can live (section 7), the browser path without HTTPS (section 10) and the
questions for the Leither developer (section 16); updated 2026-12-09 with the
maintainers' draft answers of 2026-12-08 and our measurements of 2026-12-09
(section 16); updated 2026-12-10 with the recovery phrase, D2 option (b)
(section 6.4).
**Applies to:** household mode, where the identity service on `127.0.0.1:4811` holds
each user's Leither authority and writes their drive, identity and catalog MiMeis with
`private_right` 0. The legacy non-household MApp mode is out of scope (section 17).
**Baseline:** Leither V0.24.81; LifeAlbum `lifedrive-v0.7.102` source.

---

## 1. Why encryption is now needed

Leither V0.24.80 and V0.24.81 closed every anonymous read route to a private MiMei.
On gen8 (V0.24.81) every read we tried without a session returns
`1101:Permission denied`, and HTTP `GET /mm/<mid>…` returns `403`. The MiMei layer
is no longer the problem.

The block layer is. The maintainers' reply of 2026-12-04
(`cfa532/Leither: cfa532-docs/integrations/lifedrive/LEITHER_READ_ACCESS_ANSWERS_2026-12-04.md`,
summarised in `cfa532-docs/reference/LEITHER_AND_MIMEI.md` section 8.1,
"V0.24.81: one denial code, ids as keys") states that ids are bearer keys by design:

- Anyone who knows a CID can fetch the content through anonymous HTTP `/ipfs/<cid>`
  or bitswap. A CID is not a rights route.
- The provide strategy is `all`: every node announces every CID it stores, private
  ones included, to Leither's own WAN DHT (`/ipfs/mimei/kad/1.0.0`). Any publicly
  reachable Leither node may join that DHT, so a peer holding a provider record
  learns the CID and can then fetch the bytes. Measured on 2026-12-09, no such automatic announcement
  was visible; see section 16, Q6.
- From V0.24.81, `MFOpenMacFile` opens any macfile id given any non-empty mid the
  caller can read. A Guest-readable share MiMei is enough.
- Revoking a LifeDrive share removes the share copy's reference only. The owner's
  catalog still references the same CID, so it stays served. Unreferenced blocks are
  deleted only when GC runs, and `PeriodicGC` collects only above 90% of
  `StorageMax`. A node that fetched a block through bitswap keeps and serves it.
- Leither will not filter the block layer and does not plan data-plane encryption.
  The maintainers recommend that LifeDrive encrypt content before it enters Leither.

LifeDrive's own requirements already cover this case.
[Household users section 11](LIFEDRIVE_HOUSEHOLD_USERS.md#11-read-isolation-is-a-release-prerequisite)
says: if the installed runtime cannot keep raw content private, restrict those
surfaces or add content encryption before enabling household mode. The owner's
decision of 2026-09-15 in the same section let an approved device read its own files
by `/ipfs/<content_id>` because a CID was hard to learn. DHT announcement of every
stored CID removes that premise.

## 2. Threat model

**What this proposal protects against**

- Anyone who learns a CID or macfile id of a household user's content: DHT peers,
  bitswap peers, other Leither nodes, people holding a revoked share link or a copied
  CID, and nodes that cached blocks.
- A replica of a user's MiMeis on another node, if LifeDrive later synchronises
  catalogs there (the hybrid-storage design expects other nodes to forward writes).
- A network observer of plain-HTTP `/ipfs/` reads, under model C (section 4).

**What it does not protect against** under models A and C (section 4)

- The node operator, root, or anyone with the identity service's state directory.
  [Household users section 4](LIFEDRIVE_HOUSEHOLD_USERS.md#4-authority-and-implementation-boundary)
  already treats the operator as trusted with plaintext and per-user keys. Only
  model B changes that.
- A compromised identity service process, or JavaScript replaced on the plain-HTTP
  page (an existing, documented limitation).
- Metadata: ciphertext size reveals plaintext size to within one segment, and the
  number and timing of writes stay visible.
- Content that is already announced. Encryption stops new exposure. It cannot recall
  CIDs that peers have already fetched (section 13).

## 3. What gets encrypted

| Object | Stored today as | Reachable by a third party through | Proposal |
|---|---|---|---|
| Files and Backups file content | IPFS DAG added by `IpfsAdd` from node staging (`staged_uploads.go`), referenced by the catalog with `MMAddRef` (`catalog.go`) | `/ipfs/<cid>`, bitswap, DHT | Encrypted with a per-file key (sections 5 to 7) |
| Upload-scratch MiMeis | File MiMei written by `MFSetData` per chunk, then `MMBackup` (`native_uploads.go`) | macfile id and CID once `MMBackup` commits them, which is also when their blocks are created and announced; not before (Q1 answer, measured 2026-12-09) | Encrypt each chunk before `MFSetData`, or retire this path in household mode (decision D10) |
| Upload-link deliveries | Catalog `deliveries` rows pointing at CIDs (`catalog_deliveries.go`) | Same as files | Same as files; the visitor uploads plaintext to the node, which encrypts on commit |
| Video conversions, network-drive imports, PhotoKit uploads | Node staging, then `acceptStagedUpload` and `importStagedFile` (`video_convert.go`, `network_import.go`, `photo_uploads.go`) | Same as files | Same as files, through the one commit path |
| Share copies | Share-content MiMei, rights `0x07276704` (Guest read), built with `files cp ipfs/<owner-cid>` and `MFSetCid` (`shares.go`, `share_staging.go`); its leaves are the owner's CIDs | Anonymous `/mm/<share>:last/` by design, and the owner's CIDs | Re-encrypted under a share key carried in the link fragment (section 8) |
| Avatar | Avatar MiMei with `private_right`, referenced by the identity MiMei with `MMAddRef` (`native_avatar.go`, `runtime.go`); clients load `/ipfs/<avatar_cid>` (`App.vue` `avatarUrl`, Android `ProfileAvatar.kt`) | `/ipfs/`, DHT | Encrypted, unless the owner decides avatars are public (D8) |
| Identity record | Identity MiMei (File type) holding the user JSON: name, bio, device public keys, labels and platforms, MiMei ids, avatar CID, conversion failures, chat-deletion policies (`state.go`, `runtime.go` `identity`) | Its CID and macfile id | Encrypted with a key derived from the user's content key |
| Catalog database | Database MiMei rows: names, folder structure, CIDs, sizes, times | Not announced: Database MiMei versions are leveldb rows, not IPFS blocks, and replicate only through `MMSyncData` to a reader with Read on the catalog (Q1 answer). The CIDs the rows name are announced as file content | Not needed against announcement. Row encryption would protect only against replicas and the operator (D9) |
| Legacy backup containers and the legacy drive MiMei | File MiMei trees, imported once into the catalog and still referenced (`backup_containers.go`) | CID and macfile id | Retired after migration (section 13) |
| Thumbnails and video posters | **Not in Leither.** Node disk cache at `<state_dir>/video-posters-v1` (`thumbnails.go`) | Not reachable through Leither | Unchanged; same trust as the state directory |
| Node-staged uploads | **Not in Leither.** `<state_dir>/incoming/` until a catalog backup containing them is verified (`staged_uploads.go`, `catalog_uploads.go`) | Not reachable through Leither | Unchanged; encrypted when they leave staging |
| Identity service state | `state.json`, `authorities/<user>/`, `transport.key` on node disk | Not reachable through Leither | Unchanged; gains the content keys (section 6) |

## 4. Where encryption and decryption happen

Three models were considered.

**Model A: node-side.** The identity service encrypts every object before it enters
Leither and decrypts for every reader. Clients receive plaintext from the service.
The difficulty is the read path. Today clients fetch committed files straight from
Leither's `/ipfs/<cid>` with byte ranges (`leitherClient.ts` `fileContentUrl`,
iOS `DriveClient.swift` and `VideoStream.swift`, Android). Under model A, plaintext
could reach a client only through `household_request` and the interpreter (512 KiB
`file_read` calls, which the 2026-09-15 decision moved away from) or through the
HTTPS download relay, which exists only on nodes with their own certificate.
AGENTS.md forbids opening another public port. Model A therefore degrades video and
large reads badly on nodes without a certificate.

**Model B: client-side (end to end).** Clients encrypt before upload and the node
never holds keys. This also protects against the node operator. It breaks every
node-side consumer of plaintext: thumbnails and posters, HEIF and RAW previews, video
conversion, the ZIP relay, PhotoKit background uploads (which send original asset
bodies), upload links from visitors who hold no key, network-drive imports, the
WeChat and LINE ingesters, and share previews. The browser runs on a plain-HTTP
origin, where `crypto.subtle` and service workers do not exist (`leitherClient.ts`
comment near `randomId`), so it would need pure-JS ciphers and could not stream
decrypted media to a `<video>` element. Key distribution between a user's devices
would also be new work, since by definition no node copy of the key exists.

**Model C: node-held keys, client-side decryption of reads.** The identity service
encrypts every write and holds the keys, as in model A. On a read, the client asks
the service (inside the existing sealed, device-signed envelope, whose reply is also
sealed) for the file's content key with its CID. It then fetches ciphertext directly
from Leither's `/ipfs/<cid>` with ranges and decrypts locally. Node-side consumers
decrypt through the service's own reader. This keeps the benefit of the 2026-09-15
decision (direct range reads, no interpreter) and closes the CID exposure. The trust
model matches model A. The cost is decryption code in the iOS, Android and web
clients.

Choosing the model is decision **D1**. The rest of this document describes model C
and notes where A or B differs.

Under model C a device holds the keys of files it has read. Revoking the device does
not revoke those keys. Today the same device keeps the CIDs and could keep the
plaintext, so this is not a new loss. The service hands a key only to an active
device of the owning user, only inside the sealed reply, and only for an object it
resolved from that user's catalog.

## 5. Ciphertext format

**Segmented AEAD.** The plaintext is split into fixed segments of `S` bytes, and each
segment is sealed separately with the file key. The nonce is the segment index plus a
final-segment flag (the STREAM construction used by `age` and Tink's streaming AEAD).
Truncation, reordering and swapping segments are all detected, and any segment can be
decrypted on its own, which is what range reads need.

**One key, one plaintext.** Every file key encrypts exactly one plaintext. A key is
reused only for byte-identical plaintext (dedup, section 7). With that rule a
counter nonce is safe and no random nonce needs storing.

**Header.** Magic and format version, cipher id, segment size, and the id of the
wrapping key generation. It holds no name, media type or other plaintext metadata.

**Cipher (decision D3).** AES-256-GCM or ChaCha20-Poly1305, both with 12-byte nonces.
iOS CryptoKit and Android `javax.crypto` (API 28 and later) support both, Go has both,
and `@noble/ciphers` provides both for the browser. XChaCha20 is not proposed: CryptoKit
does not offer it, and per-file keys make the extended nonce unnecessary. The deciding
factor is node hardware. AES-GCM is fast only with AES instructions (x86 AES-NI, ARMv8
crypto extensions). ChaCha20-Poly1305 is faster in software and in pure JS. Measure on
gen8, minipc and homepi before choosing:

```bash
openssl speed -evp aes-256-gcm
```

```bash
openssl speed -evp chacha20-poly1305
```

**Segment size.** 64 KiB is proposed. It divides `uploadMinChunkSize` (256 KiB), so
upload chunks stay segment-aligned if every chunk a client sends is a multiple of
64 KiB except the last. That has to be checked in each client's chunk-size logic before
D10 is settled. The tag costs 16 bytes per 64 KiB, about 0.025%. A range request
over-fetches at most two segments.

**Sizes and offsets.** For plaintext size `P`, header size `H` and `n = max(1, ⌈P/S⌉)`
segments, the ciphertext size is `H + P + 16·n`. Plaintext offset `o` falls in segment
`i = ⌊o/S⌋`, which starts at ciphertext offset `H + i·(S + 16)`. The catalog keeps
the plaintext size (clients display it and the ZIP plan uses it). The ciphertext size
follows from it and needs no field.

## 6. Keys

### 6.1 Hierarchy

| Key | Scope | Where it lives | Purpose |
|---|---|---|---|
| User content key (UCK) | One per user, 256-bit random | Identity service state, beside `authority.key` (for example `authorities/<user-id>/content.key`, mode 0600) | Root of the user's content keys; never in a MiMei, never sent to a client |
| Derived keys | Per user, derived from the UCK with HKDF and fixed labels | Not stored | Wrapping key for file keys; identity-record key; catalog-row key (D9); dedup-index MAC key (D4) |
| File key (DEK) | One per ciphertext object | Wrapped by the user's wrapping key, stored in the catalog row (section 7) | Encrypts one file |
| Share key (SK) | One per share, 256-bit random | Link fragment; also in the share journal if D5d keeps it on the node | Encrypts the share copy (section 8) |
| Household key | None proposed | — | Needed only for household-wide convergent dedup (D4 option b) |

Keeping the wrapped file key in the catalog row makes the catalog self-contained. A
replica node holding the catalog cannot read it without the UCK, and rotating the UCK
means re-wrapping rows, not rewriting content.

### 6.2 Relation to existing keys

- `authorities/<user>/authority.key` is the user's Leither identity key. It is a
  signing and authority credential, and
  [interim security section 3.1](LIFEDRIVE_INTERIM_SECURITY.md#31-what-the-publisher-or-host-key-means)
  says it is not a file-payload encryption key. The UCK is separate and is not derived
  from it, so regenerating a Leither identity cannot destroy content.
- `transport.key` (node X25519) protects envelopes only. Unchanged.
- Device keys (Ed25519 public keys in the device records) sign requests only. They
  cannot hold an escrowed UCK unless devices gain an X25519 encryption key (D2
  option c).
- Browser sessions receive file keys per read, as other devices do. Nothing else
  changes in browser pairing.

### 6.3 Device loss, node loss and node migration

- **Device loss:** no effect on content. Keys live on the node.
- **Loss of the node's state directory:** this becomes total loss of the user's
  content. Today a lost state directory costs the user's write authority, but the
  content stays readable by CID. The service README already says to back up the
  state directory together with the MiMeis; under encryption that is a hard
  requirement. Decision **D2** chooses who else holds a copy of each UCK:
  - (a) nobody: state-directory backups only;
  - (b) the user, through a recovery phrase shown at setup and a recovery bundle
    that the phrase unlocks (section 6.4);
  - (c) each manager device, wrapped to a new per-device X25519 key, so any of the
    user's phones can restore the UCK to a rebuilt node;
  - (d) the operator, wrapped to an offline operator recovery key.
- **Node migration:** move the state directory and synchronise the MiMeis, as today.
  The UCK travels with the state, the catalog rows carry their wrapped file keys, and
  CIDs do not change.
- **Rotation:** a new UCK generation re-wraps file keys in catalog rows, which is a
  database rewrite only. If a file key itself is exposed, that file must be
  re-encrypted, which gives it a new CID.
- **Removing a user:** destroying the UCK makes that user's remaining ciphertext
  unreadable, including blocks waiting for GC or cached on other nodes. Cross-user
  dedup (D4) limits this to ciphertext no other user references.

### 6.4 Recovery phrase (D2 option b)

A phrase shown once when a user is set up lets that user rebuild their identity
service state after the node's state directory is lost, without trusting anyone
else with a key.

**What the phrase is.** The identity service generates 128 random bits and shows
them as 12 words from the BIP-39 English list, whose checksum catches a mistyped
word. The user writes them down and confirms three of them before setup finishes.
The phrase is generated, never chosen by the user: the bundle it unlocks may be
copied by anyone who holds it, so the phrase is its only protection against offline
guessing, and a chosen phrase cannot promise 128 bits. "Importing" a phrase means
typing it back in during recovery, not supplying one at setup.

**What it unlocks.** A recovery bundle per user, encrypted with AES-256-GCM under a
key derived from the phrase with Argon2id (`golang.org/x/crypto/argon2`, already a
dependency of the identity service) and a random salt stored in the bundle header.
The associated data binds the bundle type, version and user ID. The bundle holds:

- every UCK generation (section 6.1), so rows wrapped before a rotation stay readable;
- `authority.key`, so the user regains write authority over their MiMeis, not only
  read access;
- the user record, which lists the user's MiMei IDs (drive, identity, catalog, root,
  backups). These IDs are not secrets: rights, not obscurity, protect a private
  MiMei since Leither V0.24.80, and the identity record already lists them.

**Where the bundle lives.** The identity service writes a new bundle whenever its
contents change (UCK rotation, new container MiMeis) and pushes it to each of the
user's manager devices, which keep it as an opaque file. A phone holds ciphertext
only, never the phrase. To write new bundles without asking for the phrase again,
the service keeps the phrase-derived key in the state directory beside
`content.key`. That adds nothing for a thief of the state directory, who already has
the UCK and the authority key.

**Restoring.** With the identity service stopped, the operator runs a restore command
modelled on `--issue-device-recovery`: it takes a bundle exported from one of the
user's phones and the phrase, writes `authorities/<user>/authority.key`,
`content.key` and the user record, and then issues the existing one-time device
reconnect invitation (`device_recovery.go`). Content is readable again once the
user's MiMeis are present on the node, either because the Leither repository
survived or because they were synchronised from a replica.

**Who gets a phrase.** The owner gets one at node setup. Each member is offered one
at enrollment. A member who skips it is under option (a). A variant lets the owner's
phrase also wrap the members' bundles; that is option (d) with the phrase as the
operator key, and it gives the owner every member's content keys.

**How this differs from `recovery.go`.** The existing recovery export restores a
*device* to a node that still has the user's state: `restore` checks
`RecoveryHashes` and the user record on the node, both of which are lost with the
state directory. The apps no longer offer the export. The phrase bundle does not
depend on node state, so it covers the case D2 is about.

**Limits.**

- A forgotten phrase is no worse than option (a); a forgotten phrase *and* a lost
  state directory still loses the content.
- A stolen phrase together with any copy of the bundle gives full read and write
  access to that user's data, the same as a copy of their state directory. Changing
  the phrase cannot fix that, because old bundles on phones still open with the old
  phrase and contain the current UCK. A leaked phrase therefore means rotating the
  UCK (re-wrapping catalog rows) and the authority key, then issuing a new phrase.
- Removing a user (section 6.3) destroys the UCK on the node only. Bundles left on
  that user's phones still hold it, so their content stays readable to whoever has
  a bundle and the phrase.
- The phrase is not used as an `MMCreate` mark to make MiMei IDs unguessable.
  Hiding the IDs protects nothing (above), the derivation's receivers recompute the
  ID from the record's fields, so the mark is unlikely to stay secret, and a mistyped
  phrase would silently resolve to a new, empty MiMei instead of the existing one.

## 7. Catalog, dedup and `MMAddRef`

**Row format.** Today a row is
`area/parent/name/kind/cid/size/revision/created/modified/trash/original`
(`catalogEncodeObject` in `catalog.go`), and the original path is last because it
may contain `/`. The new fields (format version, wrapping-key generation, wrapped file
key in base64url, about 80 characters) go before it, and `catalogStateVersion`
advances. A row without them is a legacy plaintext row, which exists only during
migration (section 13). At 100,000 rows that adds roughly 8 MB. `MMBackup` time grows
with database size (28 s at 100,000 rows, measured on V0.24.27), so measure it again
after the change.

**Where the file key lives (decision D11).** The row is one of three places:

| Option | Catalog growth | Read cost | Rotating the UCK | Two users sharing one ciphertext |
|---|---|---|---|---|
| (a) Wrapped key in the row (as described above) | About 80 bytes per row | None extra | Re-wrap rows only | Yes: each user's row wraps the same key |
| (b) Wrapped key in the ciphertext header | None | The service reads the header before handing out a key | Re-encrypt content | No: the header is bound to one user's key |
| (c) Random salt in the header; file key derived from the UCK and the salt with HKDF | None | As (b): one small header read, which can be cached | Keep old UCK generations (the header names one); re-encrypt only if a key is exposed | No |

Option (c) removes the catalog growth and its effect on `MMBackup` time, at the price
of cross-user dedup (D4) and of one extra small read per key request.

**Reference counts.** `counts` in the catalog index, the reference journal and
`MMAddRef`/`MMDelRef` stay the same, keyed by ciphertext CID instead of plaintext
CID. On V0.24.81 `MMAddRef` checks only Write on the target MiMei, so two users'
catalogs may reference the same ciphertext CID.

**Dedup (decision D4).** Today identical bytes give the same CID, so the same photo
backed up from two phones, or by two household members, is stored once. Encryption
changes that:

- **(a) No dedup.** A random file key per upload. Copies and moves inside one user's
  catalog still reference the same ciphertext and row key, so `backup_copy_to_files`,
  trash and restore cost nothing. Independent uploads of the same bytes are stored
  twice.
- **(b) Convergent within a scope.** The file key is an HMAC, under a scope key, of the
  plaintext's SHA-256, so identical plaintext gives identical ciphertext and CID.
  - Cost: the hash must be known before the first byte is encrypted, which means two
    passes over the staged file, and the scratch-MiMei path (which encrypts as chunks
    arrive) cannot use it.
  - Per-user scope dedups across one user's devices and areas.
  - Household scope needs a household key that every user's rows depend on. It defeats
    crypto-shredding one user, and a member who holds a file key can test whether the
    node stores that file.
- **(c) Random keys plus a dedup index.**
  - How it works: the service keeps an index from a MAC of the plaintext hash to the
    existing ciphertext CID and its file key. When a commit matches, the new ciphertext
    is dropped, and the row references the existing CID with that key wrapped for this
    user.
  - Streaming: encryption can still happen while bytes arrive, because the hash is
    computed alongside and checked only at commit.
  - Across users: user B's row wraps the shared key under B's UCK, and B's catalog
    references A's CID. Destroying A's UCK leaves B's access intact, which is correct.
  - State: the index is new state on node disk. Losing it loses only future dedup.

To size the cost of (a), measure today's duplicate fraction on gen8 and minipc: the
number of CIDs referenced by more than one row or more than one catalog.

## 8. Share links

**Today.** A file or folder share is an isolated share-content MiMei with Guest read
rights. Its tree is copied from the owner's CIDs, so its leaves are the owner's CIDs.
The visitor reads `/mm/<share-mid>:last/<name>`. Revocation marks the record revoked,
deletes the share MiMei's versions, and forgets the record (`shares.go`). The owner's
CIDs stay referenced by the catalog and stay served.

**Proposal: a share-specific key in the link fragment.**

- Each share gets a random share key. Creating the share decrypts each selected file
  with the owner's file key and re-encrypts it under a per-file key derived from the
  share key. The re-encrypted tree is committed to the share MiMei with `MFSetCid`, as
  today. The share's CIDs are unrelated to the owner's.
- The link carries the key in its fragment:
  `https://lepan.org/share/<token>?n=<sender-node-id>#k=<share-key>`. A fragment is
  not sent to the gateway, AV1 or Cloudflare. The landing page passes it on to the
  plain-HTTP client, whose destination already uses a fragment for the token
  (`http://drive.lepan.org/?n=<node>#share=<token>`). `lifedrive://share/…` links carry
  it the same way.
- The node-side gate (token, expiry, viewer limit, password) is unchanged. A visitor
  needs both the token's permission and the key.

**What revocation then means.**

1. A revoked or leaked link never exposed the owner's CIDs or file keys, so it gives
   no access to the owner's own content.
2. Sharing the same item again creates a new share key and new ciphertext. Holders of
   the old link cannot read the new share. Revocation is re-keying.
3. The old share ciphertext stays served until GC runs, and in bitswap caches. Someone
   who kept the old key and the share's CIDs can still decrypt it. That person already
   had access and could have kept the plaintext.

Whether old share bytes are actually deleted depends on Leither GC, which runs only
above the 90% watermark unless `repo gc` is forced. An application session cannot
release content: `RepoGC` and `IpfsPinRm` are for the node's system identity only, and
`repo gc` collects the whole repository (Q2 answer). The identity service could run it
through the Leither CLI, which it already calls as the node's identity. Until GC,
unreferenced blocks also stay announced. **D5e:** after a revocation, does LifeDrive
force a whole-repository GC or accept the delay?

**Alternatives and sub-decisions (D5)**

- **D5a: re-encrypt or wrap keys.** Re-encryption, as proposed above, costs one
  read, decrypt, encrypt and `IpfsAdd` pass over the shared bytes. It also stores them
  a second time for as long as the share lives, where today a share copy costs almost
  nothing. Asynchronous share creation already exists (`share_create` with
  `async=1`, `share_creation.go`). The cheaper alternative keeps the owner's
  ciphertext CIDs in the share copy and puts a manifest of the owner's file keys,
  encrypted under the share key, in the share MiMei. Creation stays instant, but a
  former visitor who saved those file keys keeps access to exactly those files for
  as long as the owner keeps them, because the owner's CIDs stay served. Users would
  have to be told.
- **D5b: password-protected shares.** Today the node compares
  `sha256(token:password)`. The share key could additionally be wrapped under a
  password-derived key (scrypt or Argon2, run in pure JS in the browser, tuned for
  phones). Then a link without the password cannot decrypt ciphertext obtained
  around the node's gate.
- **D5c: bare-CID links.** `https://lepan.org/ipfs/<cid>` links and `ipfs_pin`
  (`native_pins.go`) give only ciphertext once content is encrypted. Either retire
  bare-CID sharing of private files, or add `#k=<file-key>` and let `ipfs_pin`
  accept the key and wrap it for the recipient.
- **D5d: does the node keep the share key?** Share previews (`share_previews.go`),
  share ZIPs and HTTPS share downloads are served by the node. If the node keeps the
  share key in the share journal, they keep working. Alternatively, previews can come
  from the owner's originals, which the node can map, and the node never keeps the
  share key. The trust model is the same either way.

**Upload links** are unchanged for visitors: they upload plaintext to the node over
the link's upload path, and the node encrypts on commit (`link_uploads.go`).

**Visitors in a browser** decrypt in JS what they fetch from `/mm/`. Images and
small files are straightforward. Large downloads are not: on a plain-HTTP origin a
page cannot stream a decrypted file to disk (no File System Access API, no service
worker), so the decrypted file is assembled in memory as a Blob. That needs a size
cap, which is part of D6. On a node with a certificate the HTTPS relay can stream
decrypted share downloads if the node keeps the share key (D5d).

## 9. Thumbnails and video posters

The identity service generates them with FFmpeg from a loopback HTTP listener it
serves itself (`thumbnails.go`, the `input := "http://" + listener.Addr()…` line).
That listener reads through the decrypting reader with ranges. RAW and HEIF previews
read small ranges; segment access keeps them cheap.

Video conversion is different: it points FFmpeg at Leither's `/ipfs/<cid>` directly
(`video_convert.go`, `input := … + "/ipfs/" + job.CID`). It must switch to the same
loopback decrypting listener. An internal listener is allowed by AGENTS.md.

Results stay in the node disk cache and are never stored in Leither, so nothing
changes there. Clients receive thumbnail bytes inside sealed replies, as today. Client
cache keys that include `content_id` keep working; the CID is now the ciphertext's.

## 10. Video streaming and range reads

Under model C every client reads ciphertext from `/ipfs/<cid>` with ranges and
decrypts the covering segments.

- **iOS.** AVPlayer goes through an `AVAssetResourceLoaderDelegate` with a custom
  scheme. VLC (`VLCVideoView.swift`) needs a URL, so it goes through a loopback
  decrypting proxy inside the app. The Files Provider extension
  ([iOS Files Provider](LIFEDRIVE_IOS_FILES_PROVIDER.md)) also reads content and
  needs the same decryption.
- **Android.** A Media3/ExoPlayer custom `DataSource`. VLC (`VlcVideoPlayer.kt`) goes
  through a loopback proxy. `ProfileAvatar.kt` and other direct `/ipfs/` reads need
  the same change.
- **Browser on a plain-HTTP origin (decision D6).** There is no service worker and no
  WebCrypto, so a `<video>` element cannot read decrypted bytes by URL.

  **Why the page stays on plain HTTP.**
  - Leither serves no TLS on its port, and its entry injector hardcodes `http://`
    ([universal app and HTTPS](LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md#measured-constraints)).
  - Households often cannot open ports 80 or 443.
  - The owner's assessment (2026-12-05) is that Leither is unlikely to adopt ordinary
    HTTPS, because it identifies nodes by key rather than by DNS name.
  - So HTTPS on the Leither port is not counted as an option. Confidentiality does not
    depend on it: under model C, ciphertext crosses the network and the page decrypts
    it in JS. Only the playback API is missing.

  The options:
  - (i) Media Source Extensions fed with segments decrypted in a Worker. This works
    only for fragmented MP4 and WebM; phone MOV and MP4 files are usually not
    fragmented.
  - (ii) The node keeps a fragmented playback copy of each video, remuxed with
    `ffmpeg -c copy` (no re-encoding), so option (i) works for every video.
    - Cost: video storage doubles. Replacing the original with the fragmented file
      instead would mean backups are no longer byte-exact.
    - HEVC support in Media Source Extensions depends on the browser and the device.
  - (iii) Download the whole video to a Blob first. This means waiting and a memory cap.
  - (iv) Decrypted streaming from the identity service through the HTTPS relay, on
    nodes with a certificate.
  - (v) A streaming route on the Leither port that Leither forwards to the identity
    service on loopback, with byte ranges and without holding the application's one
    call slot.
    - The node would then serve decrypted video to `<video>` over plain HTTP. The bytes
      would cross the network unencrypted, as `/ipfs/` reads do today, but stored
      content would stay encrypted and unannounced.
    - It needs a Leither feature: question Q3 in section 16.
  - (vi) `household_request` `file_read` through the interpreter, which is slow and is
    the path the 2026-09-15 decision moved away from.
  - (vii) On the home network: the identity service serves decrypted byte ranges to
    `<video>` from a listener bound to private addresses only, not a public port.
    - The web app is used mainly on the LAN, so this covers its main case without any
      Leither feature.
    - A LAN-only relay like this was built and dropped on 2026-11-16, once 8443 took
      over ([download options](LEPAN_DOWNLOAD_OPTIONS.md#without-ssl)).
    - Whether it fits the public file transfer rules in `AGENTS.md` is the owner's
      call. Q3 then matters only for browsers away from home.
  - A decrypting route served by the MApp itself is not available, because the
    interpreter has no cryptography.

  Without (v), the likely combination is (vii) at home, (iv) where a certificate exists,
  and (iii) elsewhere, possibly with (ii). Away from home, on nodes without a
  certificate, that is a real regression for browser video.
- **Seeking** costs at most one extra partial segment at each end of a range.
- **Integrity.** A corrupted block produces an authentication error rather than wrong
  frames.

## 11. HTTPS download relay and folder ZIPs

The relay (`download_relay.go`) streams drive downloads planned in
`drive_downloads.go` and built by `network_zip.go`. Catalog files are read through
`readContentContext` (`catalog_content.go`), the single node-side content reader, so
the decrypting reader goes in there.

The ZIP layout stays reproducible byte for byte, because the plan uses plaintext
sizes (the catalog's `Size`), CRC-32 is computed over plaintext, and decryption is
deterministic. A resumed download starts decrypting at the segment that contains
the offset.

Network-drive (SMB) content is not in Leither and is unaffected.

On nodes without a certificate the browser builds folder ZIPs (up to 4 GiB) from
bounded reads over the Leither port. It now also decrypts each file in a Worker. The
ZIP is already held in memory, so memory use does not change; CPU use does.

## 12. Write paths

Every writer of user content must go through one encrypt-and-add function in the
identity service. Nothing else may add plaintext user content to Leither. The
inventory, from this source:

| Writer | Today | Under encryption |
|---|---|---|
| Node-staged uploads, deliveries, PhotoKit uploads, video conversions, network imports | `acceptStagedUpload` then `importStagedFile` (`staged_uploads.go`), called from `catalog_uploads.go` and `catalog_deliveries.go`; file in `<state_dir>/incoming/` | Encrypt the staged file, then `IpfsAdd` the ciphertext. This needs one file's size of extra disk during import, unless bytes are encrypted while they are staged, which D4 options (a) and (c) allow and (b) does not |
| Scratch-MiMei uploads | `MFSetData` per chunk into an upload-scratch MiMei (`native_uploads.go`), `MMBackup`, then `FilesCopy` into the drive work tree | Encrypt each chunk before `MFSetData`, which requires segment-aligned chunks, or retire the path in household mode (D10). Chunks written through the MiMei handle stay on node disk until `MMBackup`, which creates and announces the blocks (Q1 answer, measured 2026-12-09). Encrypting before `MMBackup` is therefore enough to keep plaintext out of the blockstore |
| Avatar | `MFSetData` into the avatar MiMei (`native_avatar.go`) | Encrypt first (D8) |
| Identity record | `MFSetData` into the identity MiMei (`runtime.go` `identity`) | Encrypt with the identity-record key. The read-back comparison then compares ciphertext |
| Share copies | `files cp ipfs/<cid>` into a staging tree (`share_staging.go`), then `MFSetCid` | Re-encrypt under the share key (section 8) |
| Pins of shared CIDs | `IpfsPinAdd` and `FilesCopy` (`native_pins.go`) | D5c |
| Copies and moves inside a drive | `FilesCopy` (`native_writes.go`, `native_uploads.go`) | Copy ciphertext. The row keeps its key; nothing is re-encrypted |

The WeChat and LINE ingesters were not traced for this proposal. Confirm that they
commit through `acceptStagedUpload`.

## 13. Migrating existing unencrypted content

**What users must be told.** Content backed up before migration was announced by CID,
and anyone who fetched it may have kept it. Encryption stops new exposure and protects
what is stored afterwards. Old plaintext CIDs stay served until Leither GC removes
them, and other nodes that cached them keep serving them.

**Order.**

1. Release clients that read encrypted rows. An older client that fetched a new
   ciphertext CID would show garbage, so the identity service advertises the
   capability in `health`, and the release gates on it.
2. Run the server migration.

**Per-user job.** A background job in the identity service, resumable through a
journal like the existing catalog-reference journal:

1. Create the UCK.
2. Encrypt and rewrite the identity record and the avatar.
3. For each row without key fields: read the plaintext through the loopback gateway,
   encrypt it, `IpfsAdd` it, and in one catalog transaction set the new CID and
   wrapped key. Adjust references through the journal: `MMAddRef` the new CID,
   `MMDelRef` the old one. Rows that share one plaintext CID migrate once. Build the
   dedup index (D4 option c) as the job goes.
4. Migrate deliveries the same way.
5. **Existing share copies reference plaintext CIDs (D7b).** Either revoke them and
   tell owners, or republish each under a share key. Existing links lack the `#k=`
   fragment, so republishing breaks them as well. Or leave them until they expire,
   while their plaintext CIDs stay served. Shares without expiry make the last option
   indefinite.
6. **Legacy backup containers and the legacy drive MiMei** still reference plaintext.
   Delete their versions with `MMDelVers` once their content exists encrypted in the
   catalog. This is destructive and is decision D7c.
7. Remove legacy-row handling from clients and the service once every user's
   migration has finished. Legacy rows carry an explicit format version, so the
   dual-format read is a bounded migration state, not a permanent fallback.

**Storage during migration.** Until old plaintext is collected, both copies exist, so
migrated data can take up to twice its size. Because GC collects only above the 90%
watermark, plaintext lingers, and stays announced, unless `repo gc` is run. Only the
node's system identity can run it, for the whole repository (Q2 answer). **D7d:** does
migration end with a forced GC run by the operator, the installer, or the identity
service through the Leither CLI? Do not start a batch unless free
space under `StorageMax` covers the batch plus a margin.

**Time.** The job makes one read, encrypt and `IpfsAdd` pass over all content, and I/O
probably dominates. For example, 500 GB at 50 MB/s takes about 2.8 hours, and at
15 MB/s about 9.3 hours. Measure the real rate on each node before scheduling.

## 14. Costs

Nothing here has been measured yet. The figures are orders of magnitude for planning,
to be replaced by measurements on gen8, minipc and homepi.

The base design costs about one cipher pass per byte written and per byte read. The
serious penalties come from a few specific choices, and most of those have a cheaper
option. The table separates the two.

| Where | Cost | Inherent? |
|---|---|---|
| Reads on phones, including video | One decryption pass on the device. Phones have hardware AES and fast ChaCha20, far faster than the network link. | Yes, but negligible |
| Writes on the node | One encryption pass per byte. `IpfsAdd` already hashes every byte. With AES instructions (x86 AES-NI, ARMv8 crypto extensions) the cost is noise. Without them, AES-GCM can fall to tens of MB/s while ChaCha20 stays at a few hundred MB/s. | Yes; small if the cipher suits the hardware (D3; check with `grep -m1 -o aes /proc/cpuinfo` and `openssl speed`) |
| Thumbnails, posters, ZIP relay, video conversion | One decryption pass, small next to FFmpeg and disk. | Yes, small |
| Decryption speed in the browser | A pure-JS ChaCha20 library in a Worker runs at roughly a few hundred MB/s on a desktop and less on a phone, still above most network rates. Workers are allowed on plain-HTTP pages. | Not the real problem |
| **Browser video on nodes without a certificate** | The page cannot hand decrypted bytes to `<video>` by URL, so a video downloads in full before it plays (section 10). | **At home, avoidable with a LAN-only listener (D6 option vii). Away from home, yes, unless Leither adds a streaming route (Q3) or the node keeps fragmented playback copies (D6)** |
| **Share creation with re-encryption** | A folder share costs a full read, encrypt and `IpfsAdd` pass, and a second copy of the shared bytes for as long as the share lives. Today a share is almost instant and costs almost no space. | **No.** The key-wrap option (D5a) keeps shares instant, with weaker revocation |
| **Catalog size** | About 80 extra bytes per row could nearly double a row. `MMBackup` time grows with database size (28 s at 100,000 rows, measured on V0.24.27). | **No.** Option (c) of D11 keeps rows unchanged |
| Dedup | Storage, not speed. With D4 option (a), today's duplicate fraction (to be measured) is stored again. | **No.** D4 option (c) keeps it close to today |
| Ciphertext format | About 0.025% plus a short header per file. | Yes, negligible |
| Block-level dedup | IPFS dedup of identical blocks across similar files is lost (rare for media). | Yes, small |
| Migration | Hours per node, once (section 13), and up to twice the migrated data until GC. | One-time |

**The leaner variant.** If the owner takes the cheaper option at each point, ordinary
use costs about one cipher pass per byte, and browser video away from home, on nodes
without a certificate, remains the one real regression:

- key-wrap shares (D5a);
- a salt in the header instead of a wrapped key in the row (D11 option c);
- a dedup index (D4 option c);
- a cipher chosen per node after a speed check (D3).

These choices trade against other properties: revocation strength, cross-user dedup,
and key rotation. The decisions in section 15 name those trades.

## 15. Open decisions

| # | Decision | Options | Notes |
|---|---|---|---|
| D1 | Encryption model | A node-side; B end to end; C node keys, client decryption | This document assumes C; section 4 |
| D2 | Who besides the node holds each user's content key | (a) state backup only; (b) recovery phrase shown at setup, unlocking a bundle kept on the user's phones; (c) manager devices; (d) operator key | Losing the state directory loses content under (a); sections 6.3 and 6.4 |
| D3 | Cipher and segment size | AES-256-GCM or ChaCha20-Poly1305; 64 KiB proposed | Needs `openssl speed` on every node and a check of client chunk sizes; section 5 |
| D4 | Dedup | (a) none; (b) convergent per user or household; (c) random keys plus an index, per user or household | Measure today's duplicate fraction; section 7 |
| D5a | Share copies | Re-encrypt under the share key, or wrap the owner's file keys | Revocation strength against cost; section 8 |
| D5b | Password-protected shares | Wrap the share key under a password-derived key, or keep the node-side check only | — |
| D5c | Bare-CID links and `ipfs_pin` | Retire for private files, or add `#k=` | — |
| D5d | Node keeps share keys | Yes (previews, relay), or derive previews from originals | — |
| D5e | GC after revocation | Force GC, or wait for the watermark | Q2: only a whole-repository `repo gc` by the node's system identity |
| D6 | Browser video and large downloads on nodes without a certificate | MSE; fragmented playback copies; Blob download with a cap; HTTPS relay only; a Leither streaming route; `file_read`; a LAN-only listener at home | HTTPS on the Leither port is not an option; Q3: Leither offers no streaming route and promises none; section 10 |
| D7a | Rollout order | Clients first, then migration | Section 13 |
| D7b | Existing share links | Revoke, republish, or leave until expiry | — |
| D7c | Legacy backup containers and legacy drive MiMei | Delete versions after migration, or keep | Destructive |
| D7d | Forced GC at the end of migration | Yes or no | Plaintext stays served otherwise |
| D8 | Avatars | Encrypted and served through the service, or treated as public profile data | Other members' clients show avatars |
| D9 | Catalog row encryption | Encrypt row values (and hash the path-keyed `deliveries` fields), or not | Q1: catalog rows are not announced, so only replicas and the operator are at stake |
| D10 | Scratch-MiMei upload path | Encrypt segment-aligned chunks, or retire it in household mode | Q1: chunks become announced blocks at `MMBackup`, not before; also depends on client chunk sizes |
| D11 | Where the file key lives | (a) wrapped in the catalog row; (b) wrapped in the ciphertext header; (c) a salt in the header, key derived from the UCK | Catalog growth against cross-user dedup and rotation; section 7 |

## 16. Questions for the Leither maintainers

The full questionnaire is
`cfa532/Leither: cfa532-docs/integrations/lifedrive/LEITHER_ENCRYPTION_AND_BROWSER_QUESTIONS.md`
("Leither questions III"). It uses the same numbers. The maintainers answered it in a
draft reply on 2026-12-08, recorded in
`cfa532-docs/integrations/lifedrive/LEITHER_ENCRYPTION_AND_BROWSER_ANSWERS_2026-12-08.md`;
the answers follow the table. Security questions come first; the table is in priority
order:

| # | Question | Decides | Priority |
|---|---|---|---|
| Q1 | Do the versions of a Database MiMei (the catalog after `MMBackup`) and the mutable `cur` of a File MiMei before any `MMBackup` (upload scratch) become blocks that `provide=all` announces? | D9, part of D10 | 1 (security) |
| Q6 | Does a node behind NAT with nothing forwarded still serve its blocks to Leither peers, or to another node's `/ipfs/` gateway? Is there an existing setting that keeps a node out of the WAN DHT or stops it serving WAN peers? | How exposed existing content on most nodes is, and so how urgent migration is (section 13) | 2 (security) |
| Q2 | Can an application session release specific unreferenced CIDs at once, or is `repo gc` system-only and whole-repository? | D5e, D7d | 3 (security) |
| Q5 | Is there an intended way for an application to encrypt for a Leither user (for example, sealing to a uid's public key)? | D2 option (c), sharing between users | 4 (security) |
| Q4 | Is there an intended way for a browser to authenticate a node, and the scripts it serves, without HTTPS? | The plain-HTTP delivery limitation (section 17) | 5 (security) |
| Q3 | Would Leither forward a path prefix on its port to an application's loopback service, streaming with byte ranges and without holding the application's call slot? If not, what path does it recommend for a browser to receive such a stream from a node without a certificate? | D6 option (v), and so whether browser video regresses away from home | 6 (convenience) |

Q6 can also be measured without the developer: back up a test file on a node with
nothing forwarded, then request its CID from another node.

**Answers (maintainers' draft reply, 2026-12-08).** Nothing was promised; Q2(b), Q3,
Q4 and Q5 are recorded but not scheduled. We measured the parts on write paths and
NAT on 2026-12-09, on a V0.24.78 node behind NAT, and both held.

- **Q1.** `provide=all` announces every block when it is written to the blockstore.
  Database MiMei versions are leveldb rows, not blocks, so catalog rows are not
  announced (D9); the CIDs they name are. A File MiMei written through a handle
  (`MMOpen` + `MFSetData`, as `native_uploads.go` does) stays on node disk until
  `MMBackup` creates and announces the blocks (D10). Temp-file writes (`MFOpenTempFile`
  + `MFTemp2*`, used by the MApp's upload link and profile upload) are announced as
  they are written. Unreferenced blocks stay announced until GC.
- **Q6.** A node behind NAT serves its blocks to peers it is connected to, including
  nodes it dialled. Strangers usually cannot dial in, since hole punching, relays and
  port mapping are off by default. No setting keeps a node out of the WAN DHT. Existing
  plaintext on most nodes is therefore readable by their connected Leither peers, which
  keeps migration urgent (section 13). Measured: a stranger could not fetch from the
  NAT node; a node it had dialled fetched at once; and a stranger connected to that
  node then fetched the copy in under 2 s. Content behind NAT spreads through the
  first peer that fetches it. Setting `Provide.Enabled=false` in the node's `ds/config`, to match
  the standalone design (`LIFEDRIVE_DESIGN.md` section 10), kept explicit MiMei provides
  and `mimei sync` working but did not stop a connected peer fetching a known CID.
  Contrary to the Q1 answer, no automatic block announcement was visible at all:
  `ipfs findprovs` finds an explicit `ipfs provide` within seconds, but listed no
  provider for blocks added up to an hour earlier, nor for the application version held
  for days by three nodes. Exposure comes from CIDs that leak and from peers connected
  to the node, not from the DHT listing every CID.
- **Q2.** No release for applications: `RepoGC` and `IpfsPinRm` are for the system
  identity only, and `repo gc` collects the whole repository (D5e, D7d).
- **Q5.** No key facility; applications can only sign. LifeDrive keeps its own key
  management (D2).
- **Q4.** No way for a browser to authenticate a node; an in-page check would arrive
  over the same plain HTTP. The limitation in section 17 stands.
- **Q3.** No streaming route or streaming entry, and none promised. Away from home,
  browsers on nodes without a certificate keep the limits in section 10 (D6).

The questionnaire does not ask for HTTPS on the Leither port, filtering of the block
layer, or data-plane encryption. The first is judged not to fit Leither; the other two
were declined on 2026-12-04.

## 17. Out of scope and related

- **Legacy non-household mode.** The MApp runs in the `ixgo` interpreter, which has no
  cryptography packages.
- **Confidentiality from the node operator** needs model B.
- **Upload chunks in transit.** With `binary_chunks`, a chunk travels beside the
  sealed packet and only its SHA-256 is signed (`householdClient.ts`,
  `householdCall`). On a plain-HTTP node the bytes cross the network in the clear.
  Storage encryption does not change this; model B would. It deserves its own fix.
- **Plain-HTTP delivery of the web app's JavaScript** remains a documented
  limitation.
- **Network drives (SMB)** are not stored in Leither and are unaffected.

## Sources

- Leither: `cfa532-docs/integrations/lifedrive/LEITHER_READ_ACCESS_QUESTIONS_2.md`;
  `LEITHER_READ_ACCESS_ANSWERS_2026-12-04.md`; `cfa532-docs/reference/LEITHER_AND_MIMEI.md`
  section 8.1, "Read gate in V0.24.80" and "V0.24.81: one denial code, ids as keys".
- Identity service (`apps/lifedrive-identity/`): `catalog.go`, `catalog_content.go`,
  `shares.go`, `share_staging.go`, `share_previews.go`, `share_creation.go`,
  `native_reads.go`, `native_uploads.go`, `native_avatar.go`, `native_pins.go`,
  `native_writes.go`, `runtime.go`, `private_access.go`, `state.go`, `recovery.go`,
  `device_recovery.go`, `transport.go`, `staged_uploads.go`, `catalog_uploads.go`,
  `catalog_deliveries.go`, `photo_uploads.go`, `video_convert.go`, `network_import.go`,
  `thumbnails.go`, `download_relay.go`, `drive_downloads.go`, `network_zip.go`,
  `link_uploads.go`, `backup_containers.go`, `README.md`.
- MApp server (`apps/lifedrive-server/`): `upload_entries.go`, `file_entries.go`,
  `ipfs_entries.go`.
- Web client (`apps/inoku-web-demo/src/`): `householdClient.ts`, `leitherClient.ts`,
  `App.vue`.
- Native clients: iOS `DriveClient.swift`, `VideoStream.swift`,
  `SharedFileLink.swift`; Android `ProfileAvatar.kt` and `README.md`.
- LifeDrive documents: [Household users](LIFEDRIVE_HOUSEHOLD_USERS.md),
  [Interim security](LIFEDRIVE_INTERIM_SECURITY.md),
  [Shared links](LIFEDRIVE_SHARED_LINKS.md), [Hybrid storage](LIFEDRIVE_HYBRID_STORAGE.md).
