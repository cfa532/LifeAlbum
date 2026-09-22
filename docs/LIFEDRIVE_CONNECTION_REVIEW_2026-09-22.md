# LifeDrive connection review — September 22, 2026

The same LAN does not prevent these failures: MiniPC has confirmed Leither
crashes and internal message-queue stalls, while the clients have route-selection
and error-classification weaknesses. Quieting the notification alone does not
repair those causes. The exact request behind the 11:49 screenshot remains
unidentified; the findings below distinguish live evidence from source risks.

## Scope and observed state

Read-only inspection covered iOS and Android discovery, transport, retry and
background reporting; the web household transport; the MApp-to-identity-service
bridge; identity-service dispatch, persistence and storage RPCs; and MiniPC's
service journal and application logs. No tests, traffic load, file mutations,
service restarts, installations or deployments were performed.

- User confirmed MiniPC is the affected node.
- MiniPC Ethernet: `192.168.5.4/24`; connected Mate 30 Wi-Fi:
  `192.168.5.29/24`. They are on the same subnet.
- Mate 30 installed app: `0.1.8`, version code `10`.
- MiniPC Leither: `V0.24.29`; local LifeDrive release manifest: `0.7.40`.
  The manifest identifies installed metadata, not proof of the interpreter's
  currently cached application version.
- Identity process: PID `1911093`, started 11:02:48 CST, running binary SHA-256
  `b1ffb72b40501d84b7637bb1828823f712ad793835539489f0aa810702e7e1c6`.
  This matches the session-recovery deployment record.
- Its loopback `/health` returned HTTP 200 in approximately 0.4 ms at inspection.
  This establishes listener responsiveness, not end-to-end drive availability.
- Current resource samples showed no sustained CPU saturation or disk-space
  shortage (approximately 1.4 TB available). They do not exclude earlier stalls.
- Android release protections prevented reading the saved route or active
  socket table. The phone's actual application route at 11:49 is unverified.

## 1. P1 — Leither is crashing inside its cache (confirmed)

`leither-tweet.service` journal records two crashes on September 22:

| Crash (CST) | Restart | Failure |
| --- | --- | --- |
| 10:00:31 | 10:00:42 | `fatal error: concurrent map writes` |
| 11:32:10 | 11:32:20 | `fatal error: concurrent map writes` |

The second crash's active stack passes through
`Leither/pub/cache.(*MemoryCache).delete` (`memory.go:243`), `CacheGet`
(`memory.go:91`), MiMei rights lookup, and `Apps.RunMApp`. This is a concurrency
failure in Leither, independent of the phone's Wi-Fi connection. The service
reported nine automatic restarts cumulatively; only the two above were
established for this morning.

The identity-service journal independently records loopback connection refusals
at 11:32:10, 11:32:15 and 11:32:26. The node's own service could not reach
Leither during recovery. External phones necessarily lose that service too.

Repair or obtain an upstream fix for the cache synchronization first. The
available local Leither repository does not contain `pub/cache/memory.go`, so
this review does not claim to have inspected or repaired its implementation.
Neither recorded crash alone explains an alert at 11:49.

## 2. Internal queue stalls continue after restart (confirmed; impact not isolated)

`Leither.log.2026-09-22.121` contains 158 `sendmsg-timeout` entries between
11:45:00 and 11:50:59. Their diagnostic states that a queue is full
(`len=10 cap=10`) and delivery waited three seconds without the consumer draining
it. Associated messages are `bus.SendMsg err=SendMsg timeout` and
`HandleInfo2Msg err= SendMsg timeout`.

These are internal message delivery failures, not 158 failed phone requests.
Other connection-reset entries in this window concern external peers, and
must not be counted as LAN app errors. A P2P resolution/pin retry also timed out
at 11:46:57.

Identify the owners and consumers of the full queues and ensure abandoned
progress/status receivers cannot block useful work. LifeDrive already drains
messages for selected native storage work in `runtime.go:175`; the live
evidence shows that not every affected Leither queue is being drained. The
logs do not establish that all these queues belong to LifeDrive.

## 3. P1 — Server-reported timeouts bypass native retry classification

Both apps distinguish network exceptions from ordinary application failures,
but the server can return a timeout as an RPC error or an inner error code.

- iOS `HouseholdIdentity.swift:168` creates an unclassified `HouseholdError`
  for inner errors. Its catch at line 176 classifies only transport errors.
  `HproseClient.swift:261` excludes remote errors from connection failures.
- Android `Protocol.kt:32` and line 97 turn server failures into ordinary
  exceptions. `NodeConnection.kt:85` recognizes socket/DNS/EOF failures and
  one specific unreachable message, so a remote `timeout` bypasses retries.
- The current local iOS quiet-refresh change in `AppModel.swift:597` still
  suppresses only classified connection failures. A remote timeout can therefore
  still reach a background popup. The prior change was incomplete for this case.
- The web transport already recognizes some outer RPC timeout strings in
  `leitherClient.ts:190`; the three clients do not have one consistent policy.

Use explicit transient-service error categories, with bounded retries for safe
reads and silent background handling. Preserve authorization and validation
errors. A service timeout must not by itself mark the network Offline: use the
independent node-identity probe for reachability, and do not replay ambiguous
writes merely because their response timed out.

## 4. P1 — LAN preference and route recovery are incomplete

- iOS `NodeEndpoint.swift:304` races batches of four from the combined LAN and
  public candidate list. A batch can contain both, so a public endpoint can win
  despite a reachable LAN endpoint. Sorting LAN first is not strict preference.
- Android `NodeResolver.kt:33` immediately probes the saved/invitation route
  while discovering alternatives. A working public route can win before the
  LAN candidate is even discovered. Advertised target addresses at line 43
  are not sorted into LAN and public tiers.
- iOS creates separate `NodeEndpoint` instances for drive, household and backup
  clients (`DriveClient.swift:48`, `HouseholdIdentity.swift:108`). Their in-memory
  cache and discovery jobs are independent. Retiring one instance does not
  invalidate another instance's already-held route.
- Both retry wrappers invoke the same action after two seconds without first
  retiring/replacing its failed route. Metadata route retirement occurs in the
  later node probe. With 60-second requests, a dead saved route can consume
  roughly two minutes before that probe, excluding discovery time.
- An iOS cache miss relies on external bootstrap pages before target probing;
  the saved invitation endpoint is not supplied to `NodeEndpoint`. Local
  service reachability can therefore depend on internet discovery.

Use one resolver per node in each process, retain verified local candidates,
give LAN routes a bounded preference, and refresh failed routes before a safe
read retry. Preserve node-ID verification at every new address. These source
defects are established, but their involvement in the screenshot is unproven
without the phone's selected-route record.

## 5. P2 — Timeout budgets and cancellation do not compose cleanly

Native household requests and the MApp bridge both use 60 seconds. Ordinary
identity-to-Leither RPCs allow 45 seconds; selected commits/imports allow three
minutes (`runtime.go:138`). Web `runPublic` uses a 45-second client. Operations
are layered, so inner waits, lock waits and queueing can consume the outer
deadline even on a fast LAN.

`household_rpc.go:71` adds a 60-second context, but calls the handler
synchronously. The normal handler's mutex acquisition and runtime RPC calls do
not consume that request context. Expiring it is not a guarantee the underlying
work stopped. Repeated reads may add work behind a stalled operation.

Align budgets by operation, bound queue waits, propagate cancellation where
safe, and put genuinely long work behind a resumable job/status interface.
Raising every timeout would mask the problem and increase waiting.

## 6. P2 — Persistence and logging can amplify contention; measurement is missing

The identity handler writes durable state before dispatch and after successful
requests (`main.go:330`, `main.go:353`, `main.go:386`). `state.go:220` rewrites
the state file, with file and directory synchronization, under the service
mutex. Even background reads incur this serialized work. Replay protection
must remain durable, but a smaller journal or other measured design could
reduce the cost without weakening it.

MiniPC also retains very large Leither logs. The reviewed 11:33–11:54 rotation
alone was about 271 MB. Earlier project measurements identify request-payload
logging as an I/O cost. This inspection did not measure per-request disk wait,
so it is a contributor to investigate, not a proven cause of the screenshot.

Add compact diagnostics containing operation name, selected route class,
elapsed time, retry count, failure category, and a safe correlation identifier.
Do not log signed packets, credentials, file bytes or user content. Correlate
these with service dispatch and storage timings. Current records cannot tell
which background request caused that particular popup.

## Recommended repair order

1. Fix the Leither cache crash and investigate its undrained message queues.
2. Close native timeout-classification and background-notification gaps.
3. Make LAN route selection and failed-route recovery deterministic.
4. Add safe timing/correlation diagnostics; use them to address deadline,
   queueing and persistence costs.

The earlier quiet-background edits remain local and uncommitted. This review
adds this report only; it does not deploy or claim to fix the confirmed node
faults.
