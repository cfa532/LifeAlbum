# Preview regression fix and simulator verification — September 12, 2026

The user reported broken previews and unexpected folders after the 0.7.24
deployment. The existing paired iPhone 17 simulator (iOS 26.4) reproduced icons
and blank/incomplete image previews in Files and Photos backups.

## Findings and fixes

- The two-megabyte image cutoff permanently excluded a valid 4,417,262-byte
  JPEG without an embedded preview. A bounded prefix is not sufficient for
  every image format. Visible photos now use a temporary original when needed,
  decode a 160-pixel thumbnail, and discard that temporary file.
- ImageIO returned a non-nil thumbnail for incomplete PNG/JPEG prefixes, even
  with `CreateThumbnailFromImageIfAbsent` disabled. A 325,830-byte PNG was
  incorrectly considered previewed after 32,768 bytes and appeared blank.
  Prefix decoding now accepts only an explicitly extracted complete EXIF JPEG;
  other images are decoded after all their bytes arrive. The v3 cache namespace
  bypasses older bad derivatives.
- All remote previews previously waited for the entire backup pass. One visible
  preview can now run during transfer; speculative work waits. At most one
  remote video uses a slot, preserving a slot for visible images when idle.
- iOS 18+ uses scroll visibility for visible requests and nearby prefetch rather
  than assuming every materialized lazy row is on screen. iOS 17 retains the
  compatible appearance-based behavior.
- Three `LifeDrive Files check …` folders came from earlier explicit Files
  diagnostics, not preview generation. Successful future diagnostics now move
  their generated folder to recoverable Trash. An explicit cleanup checks old
  folders for empty contents or exact synthetic filenames/bytes, skips changed
  user content, and handles existing Trash names without destroying either copy.
  The simulator's final Files listing has none of those three folders.

## Executed verification

- **21 media checks passed**, using an isolated initially empty thumbnail cache
  against the real paired node. Two repeated cases also exercised cache reuse.
  Cases included Files and another device's Photos backups.
- **Eight image/reference comparisons passed**, including the formerly blank
  PNG and larger JPEGs. These compare small pixel grids to thumbnails decoded
  from complete originals, not merely non-nil decoder results.
- The tested videos used 262,146–428,303 bytes for previews (about 256–418 KiB),
  rather than downloading their 3–38 MB originals; a 270 KB video was also checked.
- The 4.4 MB JPEG now produced a matching thumbnail in about 6.5 seconds in the
  measured run. This requires the complete temporary image; no full-video
  download fallback was introduced.
- A visible video and PNG completed with the preview store's backup flag active.
  This verifies scheduling, not throughput during an actual simultaneous upload.
- Temporary preview-original directories remaining after the checks: **zero**.
  Reference comparisons were test-only reads; production covers do not adopt
  originals into the offline file cache.
- Embedded preview parser checks passed inside the simulator: both TIFF byte
  orders, every truncated fixture prefix, invalid offsets, non-EXIF formats,
  and 1,024 deterministic malformed inputs.
- Live UI inspection showed populated thumbnails in Files and the Photos backup
  grid, including video play indicators and the previously blank PNG. Normal
  navigation between Files, Synced, Photos and its archive worked. Programmatic
  scrolling gestures were not reliably delivered, so scrolling behavior is not
  claimed as interactively verified.
- Signed simulator/device builds and device signature verification passed. The
  corrected app and Files extension were installed on **cPhone at 10:31 Taipei**.
  The simulator was relaunched without diagnostic arguments afterward.

The exact raw media results are retained locally at
`/private/tmp/lifedrive-preview-checks/final-media-results.json`.
Reproduction hooks and parser commands are described in
[the test guide](../apps/lifedrive-ios/Tests/README.md).

This correction changes the iOS client and its diagnostics. The verified npm
release remains 0.7.24; no node binary or published installer was replaced.
Physical-device UI acceptance, other codecs/large-video budgets, and an actual
concurrent backup throughput measurement remain outside this test run.


## Photos grid scrolling correction — September 12, 11:10 Taipei

The user subsequently reported severe jumping while scrolling Photos backups.
Static review found that every card's visibility callback mutated state owned
by the entire Files screen. That invalidated the folder view, repeatedly
filtered/sorted its listing and rebuilt its prefetch request. Variable filename
and folder/file label heights also gave the lazy grid inconsistent row estimates.
These are identified sources of avoidable work, not a measured CPU attribution.

- Visibility now updates a non-observable scheduler. It indexes the listing
  once per snapshot change, waits 300 ms for visibility to settle, and selects
  at most eight nearby media files without invalidating the parent view.
- The grid/list use one ordered snapshot per body evaluation. Grid cards reserve
  two filename lines and one size line, including folders, so lazy row heights
  stay consistent. Search-location labels reserve their two lines as well.
- Uncached visible previews wait 150 ms; leaving the viewport cancels that work.
  Cached covers remain immediately available.
- Cached JPEGs and ImageIO derivatives decode pixels before returning from the
  thumbnail actor/background decoder, preserving orientation and the 160-pixel
  limit instead of deferring decoding to display on the main thread.

Signed simulator and cPhone builds and signature verification passed. The real
paired-node preview check again passed all 21 cases, with six applicable
image/reference comparisons and no failures. Simulator UI inspection confirmed
Files/Photos navigation and populated covers. The final build was installed on
cPhone at 11:10 Taipei; the simulator was relaunched without diagnostic arguments.

Automated simulator drag/scroll input did not move the viewport reliably. The
five-second pre-change sample captured an idle main thread, not active scrolling.
No before/after frame-rate or CPU improvement is claimed, and physical swipe
smoothness remains unverified. No node release or remote files were changed.
