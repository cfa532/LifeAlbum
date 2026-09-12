# LifeDrive 0.7.24 deployment — September 12, 2026

## Published release

- npm `@inoku/lifedrive@0.7.24`; `latest` verified as `0.7.24`.
- npm integrity: `sha512-ENZ3SRA9HWlxs/YITUSRoI1PpLRUVBugwf0p0AVE0SRjeaKCR4ErKxk/Bqb92rSXkINjx8tUKmWjrUM9zgToWA==`.
- Source commit: `dfadf344cced270a7940be0d1871e75b67a1e888`, pushed to `main` before annotated tag `lifedrive-v0.7.24`.
- [Private release workflow](https://github.com/cfa532/LifeAlbum/actions/runs/34665663826) and [trusted npm publication](https://github.com/cfa532/lifedrive-installer/actions/runs/34665777021) succeeded. No manual publication or credential repair was needed.
- [Public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.24) is neither draft nor prerelease and has exactly `lifedrive-install.sh`, `lifedrive-bundle.tar.gz`, and `lifedrive-bundle.tar.gz.sha256`.
- Downloaded archive SHA-256: `100281dfaa307a45d81d02c048d74dffce961acdf80c634740986823629ceaeb`. Checksum and GitHub digest match. Its complete listing matches the release allowlist, includes four identity binaries, and excludes private state, publisher tooling, Apple metadata, and the hosted-demo directory. Both packaged version locations report `0.7.24`.

Run on another server hosting Leither:

```sh
npx --yes @inoku/lifedrive@0.7.24 --upgrade
```

Existing household installations also need their service manager to restart only `lifedrive-identity.service`, as the installer reports, to load the new binary. The iPhone app update is separate from npm.

## Installed components

- **MiniPC:** installed the exact npm package with `--upgrade`. Existing pairing and household state were preserved. Application publication advanced local and network `last` from version 182 to **184**. Explicit version-184 health reports `0.7.24`, household support, and no interpreter import error. Published `last` static metadata reports `0.7.24`.
- **Identity service:** installed binary SHA-256 `e5c8929b196d993796adec16aa9f051da6c8f66291c82ae3c87326a1444ab702`, matching the public archive. Service health succeeded; active PID `4191631`. Only this service restarted. Leither remained at PID `3967002` throughout deployment.
- **cPhone (iPhone 13):** signed app and embedded Files extension installed over the existing app. Bundle identifier remains `uk.inoku.lifedrive`. Device installation completed successfully without clearing data or pairing.
- **Separate browser fallback/demo:** unchanged in this release; the node's packaged browser assets and release manifest were updated.

Rollback copies are retained at `/mnt/tweet/tweet/deploy-backups/lifedrive-0.7.24.3GRphs`; the installer also retained its own application snapshot.

## Behavior and verification boundary

Photos and selected Files backups upload to a private, durable node queue. The node acknowledges stored originals, then converts and commits them to IPFS independently of the phone. Incoming uploads take priority over new conversion work. Interrupted transfers retain offsets; accepted originals remain on the node until the committed file is verified. Background failures retain diagnostics and retry checkpoints while showing neutral progress instead of raw errors.

The iPhone creates small previews from local originals or the authorized local Photos library. Visible remote files and nearby items use bounded byte reads and cache only previews; temporary preview inputs are discarded. Generated JPEGs are local to each device. Other devices independently derive previews when browsing Files or Backups. Formats that need more than the byte/time budget retain an icon; there is no full-original download fallback for thumbnails. Source photos and backed-up originals are not deleted by preview cleanup.

Validation covered static review, native and interpreted Go builds, the Vue production build, signed iOS build and signature verification, installation/service health, published-version metadata, source refs, archive contents/checksum, and npm publication. No tests, interactive backup runs, cross-device preview sessions, or throughput benchmarks were performed.

At 01:52 UTC, interpreted `ver=last` health still displayed cached `0.7.23`, although local and network `last` both pointed to 184 and the explicit-version health and static files were current. Leither was not restarted to force its cache. The changed backup implementation runs in the verified, restarted native identity service; the interpreted application source changed only its release version.
