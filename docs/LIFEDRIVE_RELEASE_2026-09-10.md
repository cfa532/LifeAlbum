# LifeDrive 0.7.22 release — September 10, 2026

## Published artifacts

- npm: `@inoku/lifedrive@0.7.22`; `latest` verified as `0.7.22`.
- npm integrity: `sha512-tWU9cfV4LJGsj1735b1edICnhdnmY0GO4xrEY1+PqAKTxnpk5k9oQqzT8iGV97975U9J9J3wC8FW80XkZrRcdg==`.
- Immutable source: `2602c296b003a6c3f4356116ccb7bd74cfb12cd1`, annotated tag `lifedrive-v0.7.22`. The release commit reached `origin/main` before the tag was pushed. Release work remained on `codex/ios-sync-download`.
- Public installer commit: `87c7ee294e061f0c1f52069fa227859759e7f576`.
- [Public GitHub release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.22): published, neither draft nor prerelease, with exactly `lifedrive-install.sh`, `lifedrive-bundle.tar.gz`, and `lifedrive-bundle.tar.gz.sha256`.
- Archive SHA-256: `190366d9411b034f3a6a1ffc68c637d051db23e687068bc298313dbb3a5d4460`; local and GitHub asset digests match.
- [Trusted npm publication](https://github.com/cfa532/lifedrive-installer/actions/runs/34434337071) succeeded.

Run on the server hosting Leither to upgrade another installation:

```sh
npx --yes @inoku/lifedrive@0.7.22 --upgrade
```

The release contains the refreshed browser pairing screen, saved browser sessions with seven-day idle expiry, folder-based browser navigation, and updated household transfer coordination. iOS Photos/Files backup and Synced browsing are in the source branch; iOS installation is separate from npm. The unrelated WeChat task's uncommitted adapter changes were not included.

## Web and MiniPC deployment

- [Hosted demo](https://inoku-lifedrive-demo.jackbmw.chatgpt.site): Sites version 14, deployment `appgdep_6aa2252fd2748191bd234037357e097a`, status `succeeded`. Its separate web-only source commit is `ac1637ddb33c4798085f7e32de20b4997c5e67f9`.
- MiniPC: publication advanced the existing application's `last` to version `176`. Explicit version-176 health reports `0.7.22`, successful household protocol/transport/RPC support, and no interpreter import error.
- Explicit version 176 and `last` serve the new manifest and matching browser bundle. Bundle SHA-256: `c3a71a399e7762bd0d4b3ace7c05a3ec5a911650cda80e8f691554018d195e9b`.
- `http://drive.lepan.org/` returned HTTP 200 with application HTML.
- Matching identity binary installed; SHA-256 `c68ed594fd673a30a757db5efddaa74ea935db0e694eb40a77d5f30ceb7a8030`. Only `lifedrive-identity.service` restarted and its health passed. Identity PID `3268107`; Leither PID `3011992` remained unchanged.
- Rollback files retained at `/mnt/tweet/tweet/deploy-backups/lifedrive-0.7.22.KA7tHW`.
- At 03:42 UTC, interpreted `ver=last` health still reported cached `0.7.21`, although version 176 health and both static asset routes were current. This cache-refresh check remains outstanding; Leither was not restarted to force it.

## Validation and operational limitation

The Go server build, identity-service cross-builds for Linux/macOS amd64/arm64, full hosted web build, and separate LifeDrive Vue build passed. Archive paths were inspected against the release allowlist; checksums passed locally and on MiniPC. No test suites were run during this release. Earlier requested iOS simulator verification is recorded separately.

[Private release workflow 34433908292](https://github.com/cfa532/LifeAlbum/actions/runs/34433908292) built successfully but failed public synchronization with an empty `GH_TOKEN`. At publication time, `LIFEDRIVE_RELEASE_TOKEN` was still missing; it was repaired in the follow-up below. The documented fallback published assets from the exact tagged source and used the public repository's successful OIDC workflow; npm was not published from the developer machine.

## Release authentication repaired

On September 10, the dedicated fine-grained `LifeDrive installer release` token
was created and stored directly as the private repository's encrypted
`LIFEDRIVE_RELEASE_TOKEN` Actions secret. It permits Contents and Workflows write
access only to `cfa532/lifedrive-installer`, with automatic Metadata read access,
no account permissions, and expiration on September 10, 2027. The broad local
GitHub CLI login credential was not reused.

Workflow commit `f6e85f95f8445466099c6bd46782accd4b752462` adds an early credential
check, explicit Git credential-helper setup, and a credential-only dispatch mode.
Manual release builds now check out the requested tag and record its actual source
commit in release notes. Workflow static validation with actionlint passed.

[GitHub Actions run 34435184333](https://github.com/cfa532/LifeAlbum/actions/runs/34435184333)
passed API authentication as `cfa532`, cloned the public repository, and completed
an authenticated `git push --dry-run`. Packaging was skipped; no public refs,
assets, or npm versions were changed by this verification. Workflow-file updates
and release-asset uploads with this credential remain for the next new-version
release to exercise.
