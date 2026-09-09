# Shared video posters — 2026-09-09

The preceding optimistic file-operation and context-menu changes were committed
as `843002a`. The user then authorized implementing video thumbnails, including
reuse across devices accessing the same MiMei node without opening videos.

## Implementation

The identity service generates small posters with FFmpeg, already installed on
MiniPC. Generation runs in a bounded background worker and reads native MiMei
ranges. The authenticated `video_poster` request returns quickly and does not
wait for decoding or re-enter the interpreter. New uploads queue generation;
existing videos queue it when first requested. The node persists private
derivatives by drive/content ID, allowing other authorized devices to fetch the
same JPEG. This is a disposable node-local cache, not a new MiMei object/revision.

The iOS Files view requests posters while video rows are visible, retries pending
results, backs off failures and cancels when rows disappear. It downloads no video
bytes for this operation. A versioned local cover-cache key upgrades old
device-generated covers once. Existing complete local videos remain a fallback
when the node cannot supply a poster. Renaming/moving content preserves its cover;
replacing content selects a different key.

The worker supports the video containers recognized by Files: MOV/MP4/M4V,
MKV/WebM and AVI. Limits and operational details are in the
[identity-service README](../apps/lifedrive-identity/README.md#shared-video-posters).

## Verification

- Go production build and signed iOS simulator build passed; `git diff --check`
  passed. No automated repository test suite was run.
- The paired iPhone 17 simulator displayed all five root video posters without
  opening any video during verification.
- MiniPC generated five JPEGs of 3,972–13,267 bytes, totaling 46,177 bytes.
  Node-local source reads totaled 11,403,264 bytes; the largest job read
  6,422,528 bytes. Each job stayed within its byte budget.
- Two fresh native readback clients resolved the same authorized drive paths and
  received all five cached JPEGs, byte-for-byte identical, without decoding again.
  This verifies node-cache reuse; it is not a two-physical-device enrollment test.
- Inspection of the five source containers found their movie indexes at the head.
  Temporary fixtures passed for head-index MP4, tail-index MP4, a 0.2-second
  tail-index MP4, AVI, MKV and WebM. All six generated valid bounded JPEGs;
  source reads ranged from 67,498 to 339,364 bytes. The short clip exercised
  fallback from the one-second seek to its first frame.

## Poster-stage deployment (historical)

The identity-service binary was staged on MiniPC, with the preceding binary
preserved in `poster-upgrade.7miCPI/previous` under its installation directory.
Only `lifedrive-identity.service` was restarted. Leither remained PID `2774643`.
Identity-service PID at the poster stage: `2927184`; installed binary SHA-256:
`78a4d3ae950b460c398085d0db6177c6319acbefe2cc2613de100184e76d5ef7`.
The signed iOS build was installed in the paired simulator. No npm release, tag,
public repository synchronization or physical-iPhone installation was performed.

The subsequent device-name deployment retained this functionality and replaced
the binary above. See [current staging status](LIFEDRIVE_STATUS.md) for the final
service fingerprint and deployment boundaries.
