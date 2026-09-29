# LifeDrive 0.7.25 deployment — September 12, 2026

## Published release

- npm `@inoku/lifedrive@0.7.25`; `latest` verified as `0.7.25`.
- Integrity: `sha512-3HN1YifM7y4hU8WGYlqyqclJLZUnYvyNZSTFaKLD2hvxihxGmhpdM2h3d9uX1eKquh8o2WMZoZHiJZiEZ6OahQ==`.
- Source commit: `58301513a45a6c73092850ee03610dae10e7b064`, pushed before annotated tag `lifedrive-v0.7.25`; remote tag verified.
- [Private workflow](https://github.com/cfa532/LifeAlbum/actions/runs/34698814523) and [trusted npm publication](https://github.com/cfa532/lifedrive-installer/actions/runs/34698914155) succeeded.
- [Public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.25) is neither draft nor prerelease and contains exactly the installer, archive, and checksum assets.
- Archive SHA-256: `0d8434a038b6665446ccf279ec03dbe4aab24dd11d608f4ddc649ba113a96179`. The npm archive on MiniPC matches the GitHub asset digest and packaged checksum. Its full listing was inspected: expected application files and four platform identity binaries; no publisher tooling, private state, hosted-demo directory, Apple metadata, or links. Packaged source and manifest report 0.7.25.

Pinned upgrade command, run on the server hosting Leither:

```sh
npx --yes @inoku/lifedrive@0.7.25 --upgrade
```

Existing household installations also need their service manager to restart only `lifedrive-identity.service`, as the installer reports.

## Installed components

- MiniPC installed the exact npm package with `--upgrade`; existing data, device keys, and pairing were preserved. Local and network application `last` advanced to immutable version **186**. Explicit version-186 health reports 0.7.25 and household transport/RPC support without interpreter import errors. Its web entry renders HTML and published `last` static metadata reports 0.7.25.
- The installed identity binary matches the public archive: SHA-256 `c393e07e7e4b64421ccaea14708c0f8c6a6c02e41cf7ecc4e3b2b99dfd3cee1e`. Service health passed, PID `208654`. Only this service restarted. Leither remained at PID `103892`.
- AV1 browser at `http://drive.lepan.org` serves the 0.7.25 manifest. Served JavaScript SHA-256 `f2c8afbf59654473bc2e323858ad61686f32e683ad11229fe2171752e8e94313` matches both the local build and node package. The browser entry retains direct script loading with a content-hash query. Nginx was not restarted.
- cPhone (iPhone 13) received the signed **Release** app and embedded Files extension, version **0.7.25 (25)**. Device inventory confirms the installed app version. Installation preserved the app identity and existing data. Automatic launch was refused because the device was locked; no interactive gesture or share-link exercise was performed.
- Rollback copies: MiniPC `/mnt/tweet/tweet/deploy-backups/lifedrive-0.7.25.kLYpWb` and installer snapshot `/mnt/tweet/tweet/deploy-backups/lifedrive-20260912T142809Z`; AV1 `/var/www/lifedrive-0.7.25-stage/previous`.

## Remaining runtime limitation

At 14:28 UTC, Leither's interpreted `ver=last` still returned cached **0.7.24**, despite local and network `last` pointing to 186 and static files reporting 0.7.25. A synthetic nonexistent share lookup through explicit version 186 reached the new resolver and returned `lifedrive.share.not_found`; the same lookup through cached `last` returned the old `lifedrive.household.access_denied`. Consequently, managed shared-link opening through `last` is not yet activated on this running node. Leither was not restarted to force its cache. This is an actual runtime limitation, not a failed npm publication.

Validation covered static review, Go builds, Vue production build, signed Release iOS compilation and signature verification, installation inventory, service health, share resolver availability, published metadata, archive contents/checksum, and source refs. No tests or operations on user files were run.
