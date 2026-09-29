# LifeDrive 0.7.23 deployment — September 11, 2026

## Published release

- npm `@inoku/lifedrive@0.7.23`; `latest` verified as `0.7.23`.
- npm integrity: `sha512-tLWzrLYs4OMNUX9EUWJepVrbZNT2gO3rolfMYtGEKuxFYxl9zlsn5UAYvCUGbczPazSey5nTuGtx5tISoIraHA==`.
- Source commit: `e2edd9a20fad5946eddc8e44e45d43b8f87a42e5`, pushed to `main` before the annotated `lifedrive-v0.7.23` tag. Working branch: `wechat-sync-plan`.
- [Private release workflow](https://github.com/cfa532/LifeAlbum/actions/runs/34561520671): succeeded, including the repaired credential check and public synchronization.
- [Trusted npm publication](https://github.com/cfa532/lifedrive-installer/actions/runs/34561676356): succeeded. No local npm publication or manual recovery was needed.
- [Public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.23): neither draft nor prerelease; exactly `lifedrive-install.sh`, `lifedrive-bundle.tar.gz`, and `lifedrive-bundle.tar.gz.sha256`.
- Downloaded public archive SHA-256: `cba511212cbea0786b54e0f4c0973c9d4d9a409375e44541c367c9bddf2ddc70`. The checksum and GitHub digest match. The complete archive matches the installer allowlist, includes four identity binaries, and contains matching version-0.7.23 metadata and Go source.

Run on the server hosting Leither to upgrade another installation:

```sh
npx --yes @inoku/lifedrive@0.7.23 --upgrade
```

## Installed components

- **cPhone (iPhone 13):** signed app and Files extension installed without removing existing pairing or data. The signed app contains `applinks:lepan.org` and the existing app/Files Keychain groups. Builds passed; no interactive sharing or pinning tests were run.
- **MiniPC:** reached at its verified private address `192.168.5.4`. The application was uploaded, backed up and published as MiMei version **182**; local and network metadata map `last` to 182. Explicit version-182 health reports `0.7.23` with no interpreter import error. Published static metadata also reports `0.7.23`.
- **Identity service:** matching source build installed and only `lifedrive-identity.service` restarted. Active PID `3763810`; health succeeded. Binary SHA-256: `2a2197db4c8a204c82197343b6b478202d8a10f9b2fba80fc68ed201693ac92e`. Leither stayed at PID `3464262`.
- **Browser fallback:** `http://drive.lepan.org` updated on AV1. Its static entry preserves direct script loading, uses a content-hash query, and serves the 0.7.23 manifest. Served JavaScript SHA-256: `f2c8afbf59654473bc2e323858ad61686f32e683ad11229fe2171752e8e94313`, matching the local release build. Nginx was not restarted.
- **Deep links:** the already deployed `inoku-deeplink` Worker and verified Apple association file route `/share/*` and `/ipfs/*` to LifeDrive. No change to the separate hosted demo was needed.

Rollback copies remain at `/mnt/tweet/tweet/deploy-backups/lifedrive-0.7.23.CVkZst` on MiniPC and `/var/www/lifedrive-0.7.23.Dji8yA/previous` on AV1.

## Behavior and verification boundary

Shared CID links offer saving on the recipient's node. The native service recursively pins the DAG, attaches the same content to Files, and verifies the committed reference. Downloading to iPhone remains in the existing Files context menu. See [shared links](LIFEDRIVE_SHARED_LINKS.md).

The final read at 04:20 UTC still returned cached `0.7.22` from interpreted `ver=last` health, despite `last` metadata pointing to 182 and the explicit version, files and identity service being current. Leither was not restarted to clear this cache. Household pinning uses the updated native identity service; the new legacy `ipfs_import` entry on this already-running publisher still depends on its interpreter cache refreshing. This is an outstanding runtime-cache limitation, not a failed npm publication.

Validation covered static review, Go builds, the signed iOS build, the Vue production build, installed service health, published-version checks, source-tag checks, public assets and npm metadata. No tests or user-data pin/download operations were run.
