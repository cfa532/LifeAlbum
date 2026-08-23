# Leither and MiMei Technical Foundation

**Status:** Application-independent technical reference
**Leither CLI reviewed:** V0.24.02, API contract version 1  
**Online documentation reviewed:** `vzhan.cn/#doc.html`, August 2026
**Reference implementation reviewed:** TweetBackendApp JavaScript and Go MApps, plus TweetWeb's browser RPC client
**Purpose:** Explain Leither, MiMei, storage types, versioning, distribution, identity, and the boundary between applications and a Leither node.

## 1. Executive Summary

Leither is a lightweight data-and-application container that combines stable data identities, versioned storage, application hosting, identity and permissions, and IPFS-compatible distribution.

The central storage unit is a **MiMei**. A MiMei has a stable external identifier, while each committed version points to immutable content. This gives applications a permanent object address without losing the integrity and deduplication benefits of content addressing.

MiMei supports two principal data types:

- **File type:** A versioned file or directory tree backed by content-addressed data.
- **Database type:** A versioned key-value database with richer data operations.

File type is the production-ready choice for applications that prioritize durable, portable, file-oriented storage. The database type provides richer operations but introduces substantially greater implementation and recovery complexity. Each application should choose its storage model according to its requirements and the maturity of the relevant Leither subsystem.

## 2. Leither System Model

A Leither installation can play several roles at once:

- **Container:** Holds MiMei data and Leither applications.
- **Storage node:** Persists immutable blocks, mutable File-type MiMei trees, versions, and local replicas.
- **Serving node:** Makes selected MiMei data available to authorized clients.
- **Provider:** Announces that it can supply the data for a MiMei or IPFS object.
- **Network participant:** Discovers peers and providers through DHT and IPFS-compatible protocols.
- **Identity endpoint:** Exposes the developing node/user key, certificate, passport, session, and rights model.
- **Application endpoint:** Hosts front-end assets and optional application logic.

Leither is therefore not simply an IPFS daemon. IPFS supplies content-addressed blocks and distributed retrieval, while MiMei supplies stable identity, mutable working state, versions, references, rights, applications, and publication semantics.

## 3. MiMei Identity

### 3.1 Stable MiMei ID

Every MiMei has a stable identifier called a `mid`. The `mid` remains unchanged when the data changes. Applications use it to open, reference, synchronize, publish, and authorize the MiMei.

This differs from an IPFS CID:

| Identifier | Meaning | Changes when content changes? |
|---|---|---:|
| MiMei ID (`mid`) | Stable identity of a logical data object | No |
| MiMei version | Named immutable state of that object | New version is created |
| CID or Mac ID | Address of immutable content or a content tree | Yes |

The stable `mid` is the application-level identity. CIDs and Mac IDs are implementation-level content identities beneath it.

### 3.2 Unique and Deterministic Creation

`mimei create` defaults to `--mark "{{auto}}"`, which creates a new identity each time. A non-auto mark, together with the other creation parameters, can derive the same MiMei identity again.

Applications can use both modes deliberately:

- A deterministic mark identifies a singleton resource whose identity must be reproducible.
- An automatic mark creates an independent object whose identity must be unique.

Marks must be namespaced by application and purpose. They are identifiers, not user-visible names.

## 4. MiMei Versions

A MiMei exposes several version views:

- **`cur`:** Mutable working state. Writers make changes here.
- **`last`:** Most recently committed backup. Normal readers use this state.
- **`release`:** A selected stable version, useful for released applications or deliberately frozen data.
- **Numbered versions:** Immutable historical backups.

The normal write lifecycle is:

```text
open cur -> apply all related changes -> backup -> last advances
```

Backing up is the commit boundary. A successful file write does not by itself mean that normal readers or other nodes can see a complete new state.

Applications should batch one logical operation—such as content plus its metadata—into one `cur` mutation and one backup. File commands that automatically flush must be used carefully so that a multi-file operation does not accidentally create partially committed history.

`restore` copies a selected historical version back into `cur`; it does not erase history. `release` selects a stable version. `delver` removes selected retained versions when policy permits.

## 5. File-Type MiMei

### 5.1 Characteristics of File Type

File-type MiMei is suitable for production file-oriented storage because it offers:

- Ordinary files and directories with understandable recovery behavior.
- Immutable content-addressed backing.
- Efficient version reuse through Merkle-DAG structure.
- Direct compatibility with large media files.
- JSON as a portable, inspectable application-object format.
- Independence from a particular database implementation.
- Recovery and export using standard file-oriented tools.

Applications that choose File-type MiMei can still maintain disposable local databases or search indexes as acceleration layers, provided those caches can be rebuilt completely from authoritative files.

### 5.2 File Operations

The installed CLI exposes the main file lifecycle through the `mimei` and `files` command families:

| Purpose | Representative CLI | Corresponding API responsibility |
|---|---|---|
| Create container | `mimei create --data-type file` | Create a File-type MiMei |
| Add local content | `mimei add --mid <mid> <path>` | Import a file or directory |
| Create directory | `mimei mkdir <path>` | Create a directory in the MiMei tree |
| Copy/link content | `mimei cp <source> <dest>` | Copy within the tree or attach an IPFS path |
| Replace root data | `mimei setdata --mid <mid> <filename>` | Set File-type content and commit metadata |
| Point to content | `mimei setcid --mid <mid> <cidpath>` | Set MiMei content from an existing CID path |
| Read/list | `mimei get`, `mimei ls` | Read files and enumerate directories |
| Commit | `mimei backup --mid <mid>` | Advance `last` from `cur` |
| Inspect | `mimei show --mid <mid>` | Read versions, rights, and state |

The lower-level `files` family supplies mutable-filesystem operations such as `cp`, `mkdir`, `mv`, `rm`, `flush`, `ls`, `stat`, and availability checking. Large or resumable uploads can use temporary-file APIs before attaching the completed immutable object to the MiMei tree.

The corresponding JavaScript MApp pattern verified against the installed API is:

| Purpose | JavaScript `lapi` operation | Contract |
|---|---|---|
| Create a File MiMei | `MMCreate(sid, appId, ext, mark, 1, right)` | Data type `1` is File; a non-auto mark deterministically resolves the same MiMei |
| Open writable state | `MMOpen(sid, mid, "cur")` | Returns the writable MiMei session used by file operations and backup |
| Open committed state | `MMOpen(sid, mid, "last")` | Opens the latest committed File MiMei version |
| Open a File-MiMei path | `MMOpenUrl(sid, "mm://<mid>:<ver>/<path>")` | Opens a file or directory from an ordinary File MiMei using its explicit versioned URL |
| Write JSON-compatible data | `MFSetObject(fileSid, value)` | Stores structured application objects without Database calls |
| Read JSON-compatible data | `MFGetObject(fileSid)` | Reads a structured object from the selected MiMei version |
| Write bytes | `MFSetData(fileSid, bytes, offset)` | Supports bounded or resumable binary writes |
| Read bytes | `MFGetData(fileSid, start, count)` | Supports bounded range reads; `-1` may be used where the installed API permits read-to-end |
| Inspect size | `MFGetSize(fileSid)` | Completion should compare actual and declared byte sizes |
| Create staging file | `MFOpenTempFile(sid)` | Creates an upload staging handle outside the committed visible tree |
| Attach staged content | `MFTemp2Files(tempSid, "/appDrive/<path>")` | Places a completed temporary upload in the writable Files directory tree |
| Mutate directories | `FilesMkdir`, `FilesMv`, `FilesRm`, `FilesCopy` | Operate on ordinary paths under the writable `/appDrive` tree |
| Flush the tree | `FilesFlush(sid, "/appDrive")` | Returns the CID of the completed directory tree |
| Commit the File MiMei | `MFSetCid(sid, mid, rootCid)` | Creates the new File-MiMei version and advances `last` to the flushed tree |
| Close a handle | `MMClose(handle)` or the installed file-close equivalent | Every successful or failed path must release opened handles |
| Commit | `MMBackup(authorSid, mid, memo, ...options)` | Creates a new immutable version and advances `last` |

The author session used for creation and backup is obtained with `BELoginAsAuthor()`. An open MiMei or file handle is not a substitute for the author session argument unless an installed overload explicitly documents that form.

### 5.3 File Paths as Relationships

File-oriented applications may represent parent-child relationships through directory nesting. For a cloud drive, the directory tree is the authoritative relationship graph and human-visible file names may be the stored path names, just as in a regular filesystem. Server entries must normalize paths, reject traversal and path separators in individual names, and define explicit conflict behavior.

## 6. MiMei References

MiMei references connect one MiMei to another or retain referenced resources. They are separate from relationships inside one File-type MiMei tree.

Applications must maintain references explicitly because Leither cannot infer semantic relationships hidden inside application files. References are relevant when:

- A primary container points to a separately shareable File-type MiMei.
- One application references an independently stored object or collection.
- A container must retain an attached immutable resource.
- A provider must synchronize a direct child MiMei together with its parent.

Leither synchronization follows direct references, not an unlimited recursive object graph. Applications must therefore define their own traversal rules and use cross-MiMei references at intentional data boundaries.

## 7. Publication, Provision, and Synchronization

These operations have different meanings:

| Operation | Meaning |
|---|---|
| Backup | Commit `cur` as a new immutable version and advance `last` |
| Publish | Announce current MiMei information so the network can discover its state |
| Provide | Announce that this node can serve the MiMei's data |
| Find providers | Locate nodes that claim to serve a MiMei |
| Synchronize | Pull selected MiMei versions and data to the local node |
| Unprovide | Withdraw this node's provider announcement |
| Unpublish | Withdraw publication of the MiMei information |

A distributed application should not treat a write as fully replicated merely because backup succeeded. It can track separately:

1. Local commit success.
2. Publication success.
3. Required provider announcements.
4. Replica availability according to policy.

The normal distributed lifecycle is:

```text
mutate cur
   -> backup to last
   -> publish MiMei state
   -> provide from approved nodes
   -> verify providers and replica health
```

Synchronization supports selecting versions and a source peer. Minimal synchronization without IPFS payloads is available for metadata-oriented recovery, while full synchronization retrieves the required content.

## 8. Identity, Sessions, and Rights

Leither identities are rooted in asymmetric keys. A node creates and retains a host key; its public-key digest identifies the node. The intended architecture uses certificates and passports for identity and delegated access, sessions for API use, and MiMei rights for authorization.

That full authentication and authorization system is still under development and should not yet be described as a production-ready application security boundary. A current practical mechanism is a per-user key file supplied to privileged operations. For example, the installed CLI exposes `--key-file` on `mimei publish` and `mimei setright`. Each user should have a distinct key; a shared node or application key would collapse user authority.

Until native delegation, verification, session, revocation, and rights behavior are production-ready, applications may place a fail-closed compatibility authorization layer in front of Leither. Such a layer can enforce application rights and then execute an allowlisted operation with the owner's configured key, but this is application-level enforcement: a node administrator or anyone holding the owner key may bypass it. Applications must disclose that limitation and retain an adapter boundary for later native enforcement.

The private key file must remain outside distributed content, application repositories, logs, diagnostics, and client requests. It is an authority/signing credential, not a content-encryption key. Loss or compromise of the only owner key may cause loss or compromise of owner authority, so encrypted offline recovery and a tested future rotation procedure are required.

The CLI accepts common connection and identity options:

- `--node`: Target node URL, ID, or configured name.
- `--key-file`: Key used to authenticate or sign a request.
- `--ppt`: Passport file.
- `--dht-ids`: Selected DHT networks where supported.
- `--api-version`: Explicit API contract version.
- `--json`: Stable machine-readable command envelope.

Applications should use the corresponding APIs directly. The CLI remains valuable for administration, diagnostics, recovery, and reproducing an API operation manually.

## 9. API Boundaries

There are three distinct integration surfaces:

1. **CLI:** Complete administrative surface with structured JSON for supported commands.
2. **External API/RPC:** Programmatic counterpart of CLI operations and the preferred integration when an application needs the full node capability set.
3. **In-container MApp API:** The runtime interface supplied to application code running inside Leither. JavaScript entries receive `request` and `args` and use built-in `lapi` operations.

CLI automation should request `--json` where supported and parse the documented envelope rather than terminal prose:

```json
{"exit_code": 0, "data": {}, "error": null}
```

An application-level MApp response is a separate contract and may use its own versioned success/error envelope.

TweetBackendApp demonstrates the JavaScript MApp model: plain handler files use built-in APIs for author login, MiMei creation/opening, temporary binary files, file objects, backup, publication, provider routing, and calls to other application entries. Its database-oriented persistence is an application choice and should not be generalized to file-oriented products.

The currently exposed in-container Go interface is not evidence of the complete JavaScript `lapi` surface. The installed CLI operations have corresponding APIs, but an application must confirm the exact JavaScript function names and argument contracts against its installed Leither version before freezing its adapter.

A file-oriented server application can therefore run inside Leither as dependency-free JavaScript and call File-type MiMei APIs directly. External API/RPC and CLI JSON remain important for administration, diagnostics, recovery, and capabilities not intentionally exposed to foreground clients; they do not require a separate Go or Node.js product server.

### 9.1 MApp Runtime and Entry Routing

Leither supports Go and JavaScript MApps, but their entry structure differs:

- A JavaScript MApp uses one self-contained `.js` file per entry. The filename without `.js` is the entry name. The file evaluates an expression such as `((request, args) => { ... })(request, args)` and uses the injected `lapi` global.
- A Go MApp is one flat interpreted package with a `RunMApp` function and an internal dispatch table. In container mode, the routing layer may place the effective entry name in `Request["entry"]` even when the positional `Entry` argument is empty.

MApps run inside the Leither interpreter and are not independent Node.js or native server processes. JavaScript entries must not assume npm modules, a Node filesystem, child processes, or third-party libraries. Go MApps must stay within the standard-library and `lapi` subset supported by the installed interpreter.

Deployment automatically registers the HTTP execution route:

```text
GET /entry?aid=<application-id>&ver=<version>&entry=<entry-name>
```

The documented `/entry` parameters are:

| Parameter | Meaning |
|---|---|
| `aid` | Backed-up application ID |
| `ver` | Application version, normally `last` for clients and `cur` only during controlled development |
| `entry` | JavaScript filename or Go dispatch entry |
| `mid` | Optional MiMei data source selected by the application contract |
| `nid` | Optional remote node identifier for cross-node execution |

`/entry` is useful for simple GET-style calls, operational checks, and debugging. It is not the preferred transport for chunked binary application traffic.

### 9.2 Browser RPC and Binary Arguments

Leither exposes Hprose RPC over HTTP and WebSocket endpoints:

```text
https://<node-or-gateway>/webapi/
wss://<node-or-gateway>/ws/
```

A browser client creates an Hprose client with an explicit allowlist of node methods and invokes a MApp through:

```javascript
client.RunMApp(entryName, request, args)
```

The two call channels have distinct responsibilities:

- `request` is a JSON-compatible parameter map. It carries `aid`, `ver`, API version, IDs, offsets, declared sizes, media types, and authorization material defined by the application.
- `args` carries positional values that do not belong in query parameters, especially binary chunks. A JavaScript upload entry should normalize a received chunk with `new Uint8Array(args[0])` before calling `MFSetData`.

Every foreground call should explicitly send the backed-up application `aid` and normally use `ver: "last"`. Binary uploads should use bounded chunks, authoritative offsets returned by the server, an increased but finite RPC timeout, and a separate completion call. The completion entry—not the final chunk write—performs validation and the MiMei backup.

TweetBackendApp's `upload_ipfs` entry and TweetWeb upload client demonstrate the proven transport sequence:

```text
open or reuse upload handle
  -> RunMApp(upload entry, metadata including offset, [Uint8Array chunk])
  -> repeat with returned handle
  -> RunMApp(upload entry, finished=true)
  -> convert or attach completed data
```

A File-tree application may keep bytes in a temporary file, attach the completed file to its final path under a writable Files directory, flush that directory, and assign the resulting root CID to the File MiMei. `MFSetCid` creates the committed File-MiMei version exposed through `last`; no catalog is required for this boundary.

### 9.3 Proven MApp Conventions from TweetBackendApp

TweetBackendApp is a useful behavioral reference for:

- `BELoginAsAuthor()` before owner-authorized creation or mutation.
- `MMCreate` with application ID, namespaced extension, deliberate mark, data type, and rights.
- `mm://<mid>:cur/...` paths for File-MiMei tree writes and `mm://<mid>:last/...` for committed reads.
- One backup after a successful logical mutation.
- Explicit application-version response envelopes so transport failure and application rejection remain distinguishable.
- Passing `aid` and `ver: "last"` when one entry calls another.
- Binary upload chunks in `args`, with offsets and session handles in `request`.
- Logging contextual entry and object identifiers without logging private keys or raw credentials.
- Closing handles on every exit path. The Go port improves on older JavaScript entries by making this invariant explicit.

Its Database calls—`Get`, `Set`, hashes, lists, and sorted sets—belong to its type-`2` MiMei model. They are not required by the MApp runtime and must not be copied into an application whose authoritative model is File type. A basic cloud drive can use ordinary directories and files directly; JSON is needed only for optional information the filesystem cannot represent.

### 9.4 Public Web Gateway Boundary

A public HTTPS application should not expose a private Leither node's entire `/webapi/` or `/ws/` surface merely to make one MApp reachable. It should use a restricted same-origin gateway that:

- Terminates public TLS.
- Proxies only the required RPC transport.
- Allows only `RunMApp` calls for an explicit application ID and entry allowlist.
- Rejects client-selected application IDs, node administration methods, arbitrary entry names, and raw key paths.
- Applies request-size, chunk-size, rate, timeout, and origin limits.
- Preserves application envelopes while separating gateway failures from MApp failures.
- Reaches the owner-controlled Leither node through a private or authenticated upstream route.

This pattern also avoids browser mixed-content and Private Network Access restrictions that arise when a public page attempts to call LAN, RFC6598, localhost, or private tailnet addresses directly. Private or Leither-hosted applications may still connect directly to a node when their browser origin and network policy permit it.

### 9.5 Leither Application Deployment Lifecycle

A Leither application has a source name and a backed-up application identity. Its basic deployment lifecycle is:

```text
application source directory
  -> lapp uploadapp <application-name>
  -> lapp backup -a <application-name>
  -> appId returned by backup
  -> mimei publish --mid <appId>
```

The application directory name identifies the source supplied to `uploadapp`. The `appId` is created when Leither backs up the application; it is not created by copying the directory or by `uploadapp` alone. Because the backed-up application is published through the MiMei publication command, the resulting `appId` is supplied as the `--mid` value.

An operator script should preserve this ordering, stop on a failed upload or backup, capture or clearly display the returned `appId`, and publish only the ID produced for the intended application. A hard-coded publication ID must be reviewed whenever a new application backup is created. Deployment credentials remain outside the application source and source-control repository.

Application backup and application publication are distinct from an application's own data lifecycle. For a file-oriented application, `lapp backup` packages the application, while `mimei backup --mid <data-mid>` commits a File-type data tree.

## 10. Operational Model for File-Oriented Applications

A file-oriented cloud-drive application can preserve the following invariants:

- Every authoritative container is File type.
- The directory tree is the authoritative parent-child relationship.
- Canonical paths identify files and folders in the fundamental API.
- File bytes and directory mutations share one MiMei backup boundary.
- Normal reads use `last`, never partially written `cur`.
- Publish and provide status are observable separately from commit status.
- Cross-MiMei references are maintained at every partition boundary.
- All caches and indexes are reconstructable from files and JSON objects.

## 11. Failure and Recovery Principles

- A failed upload must remain outside the visible directory tree until complete.
- A failed backup leaves the prior `last` version authoritative.
- A failed publication does not invalidate the local commit, but it leaves replication pending.
- A missing provider triggers repair according to replica policy.
- Conflicting writes are preserved as explicit conflict objects rather than silently overwritten.
- Restore creates a new working state based on history; destructive history deletion is a separate policy decision.
- Removal from approved providers cannot erase a copy already taken by an uncontrolled peer. Sensitive content must be encrypted before distribution.

## 12. Common Command Families

The installed V0.24.02 CLI contains these major families:

- `mimei`: Creation, file-tree mutation, versions, references, rights, publication, provision, synchronization, and inspection.
- `files`: Mutable IPFS filesystem operations.
- `ipfs`: Immutable content add/get, pinning, provider discovery, and announcements.
- `lpki`: Keys, certificates, passports, sessions, services, and application execution.
- `lapp`: Application upload, versioning, release, restoration, and domain binding.
- `getvar` and `stat`: Node identity, health, capacity, and resource information.
- `repo`: Repository size, local references, and garbage collection.
- `dht` and `swarm`: Routing, peer discovery, and connectivity.
- `route`: Path-prefix routing to MiMei applications.
- `user`: User information associated with the node.

A storage-oriented application can initially restrict its runtime dependency to `mimei`, file operations, per-user key-file authority, security-capability detection, node health, and provider discovery. Native identity/session enforcement should be adopted only after its application contract is production-ready. Application hosting, generalized DHT operations, consensus, and credit can remain separate concerns.

## 13. Verification Sources

This reference was reconciled against:

- The current public Leither documentation at `http://vzhan.cn/#doc.html`, including CLI commands, MApp structure, `/entry`, and the public `lapi` categories.
- The installed Leither `MiMei`, application, and API documentation for File-type constants and function signatures.
- TweetBackendApp's JavaScript entries for real `request`/`args`, `RunMApp`, author-session, version, backup, publication, and binary-upload behavior.
- TweetBackendApp's Go MApp for handle lifecycle, `cur`/`last` invariants, entry dispatch, and interpreter constraints.
- TweetWeb's browser client for the deployed `/webapi/` and `/ws/` Hprose transports, explicit API method lists, timeout handling, chunked binary calls, and public-gateway boundary.

Where the public documentation, installed runtime, and an older application differ, the installed runtime is authoritative for callable names and signatures. Existing applications are behavioral evidence, not a substitute for capability detection.

## 14. Reference Position

> Leither is a versioned data-and-application container and distributed serving platform. MiMei provides stable identity above immutable content, supports both File and database storage models, and combines versions, references, rights, publication, provision, and synchronization. Applications that use File-type MiMei can expose an ordinary directory tree directly and add JSON sidecars only when their product needs metadata beyond filesystem semantics.

This model is more complete than describing Leither as only an IPFS serving node.
