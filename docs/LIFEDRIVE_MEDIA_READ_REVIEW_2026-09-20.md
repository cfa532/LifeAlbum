# Native media read review — September 20, 2026

## Outcome

Android and iOS now read listed, immutable file CIDs directly through the node's
`/ipfs/<cid>` HTTP gateway. Native media no longer requests `file.ticket` or
relays bytes through `household_file`. This follows the user's explicit decision
to allow reads by a retained CID after device revocation. CID knowledge is a
read capability; revocation still protects authenticated listings and writes.
No raw CID, device credential or file content is recorded in this report.

The existing server ticket endpoints remain compatible with older installed
clients. No node deployment or interpreter import change is required. The web
client already selects the CID gateway for catalog objects.

## Findings and changes

| Path | Finding | Change |
| --- | --- | --- |
| Android photo previews | `imageCover` called `range` repeatedly; each call minted a ticket. Its initial 64 KiB request was served by a relay that fetched 512 KiB internally. | Read exact ranges directly by the listed CID. Small photos up to 256 KiB use one request. |
| Full images on both platforms | Cover generation could download an entire original, then discard it. Opening the photo downloaded the same original again. | Retain complete originals in the file cache. Android serializes preview/viewer downloads of the same file and bounds retained preview originals to a 512 MiB cache budget. iOS uses its existing 512 MiB cache. |
| Node discovery | Both resolvers could launch discovery again after each preceding discovery finished, including during repeated media reads. | At most one discovery refresh per minute while a saved route exists. Explicit route retirement remains available; Android retries a failed CID connection after retiring its route. |
| Video data | Each requested span passed through the application interpreter, JSON/base64 relay and repeated 512 KiB native calls. | Fetch HTTP ranges directly from Leither. Existing on-device range caches and bounded 1 MiB playback chunks remain. |
| iOS video startup | An uncached movie required a metadata probe even though its listing already supplied immutable CID, size and media type. | Seed the video loader's shape from the listing for CID URLs. |
| Android speculative covers | Neighbor prefetch could download a complete 64 MiB original without an embedded cover. | Stop speculative original reads above 512 KiB when no embedded thumbnail is found. A visible photo can still finish its original. |
| Range correctness | The old relay could only answer HTTP 200, requiring clients to infer range success from body size. | Direct readers require HTTP 206, the requested Content-Range, and the exact body length. Android checks headers before accepting the body and bounds its size. |

Pending ingress without a usable IPFS CID, legacy reads and non-Leither identity
endpoints retain signed reads. They do not mint tickets. Known CIDs are passed
through production iOS preview, download and File Provider call sites, avoiding
an extra lookup just to rediscover the CID.

## Validation

- Android debug compilation and packaging passed.
- Signed iPhone app and extensions built successfully.
- Updated apps installed over existing data on mate30 and cPhone.
- Read-only requests from this Mac to the saved node route returned exact HTTP
  ranges without tickets: photo 64 KiB in 237 ms and 1 MiB in 142 ms; video
  64 KiB in 106 ms and 1 MiB in 237 ms.
- These are individual network observations, not phone playback measurements or
  controlled before/after benchmarks. No automated tests were run.

## Remaining costs

First-time video poster generation still uses the node's bounded FFmpeg worker;
the client receives a small JPEG after generation completes. Photos without an
embedded thumbnail still require their original bytes for an accurate cover.
Image decoding, video codec preparation, network conditions and cold IPFS block
retrieval remain outside ticket removal. Simultaneously opening an iOS photo
while its first cover download is still running can still perform overlapping
reads; the retained original removes subsequent downloads.
