# MiniPC catalog session recovery — September 22, 2026

Backup deletion returned `2:session id is not safe!` in the Android app.
MiniPC's Leither log records the same error from `WebApi.MFOpenByVer` at
10:02:26, before the catalog mutation could begin.

Catalog opening now discards the rejected cached session, signs in again, and
retries the open once. Only that exact authentication error triggers recovery;
transactions and ambiguous write failures are not replayed. Cache eviction
compares the rejected session with the cached value so a concurrent replacement
is preserved.

## Deployment

The identity-service binary was built for Linux amd64 from MiniPC's installed
source revision `ab32ffa79e8f6199b4dcfbc83507a09b7a02b62f`, with only the changes
to `catalog.go` and `runtime.go`. Other backend changes in the current checkout
were excluded. This was a direct MiniPC service update, not an npm release.

- Installed and running binary SHA-256:
  `b1ffb72b40501d84b7637bb1828823f712ad793835539489f0aa810702e7e1c6`.
- Identity service restarted successfully as PID `1911093`; its `/health`
  endpoint returned the expected service and protocol version.
- Leither remained running as PID `1891226` throughout deployment.
- Previous binary retained at
  `/mnt/tweet/tweet/deploy-backups/lifedrive-session-fix-20260922.ZSgQaT/previous`.
- Previous binary SHA-256:
  `7b99521c9452ebada43a730b8b51be301fd9e2f16eaffd3829aee82e651a320d`.

Validation covered compilation, static review, source-scope comparison,
uploaded and running binary checksums, and service health. No tests were run
and no user backup was deleted for verification. Retrying deletion in the
phone app remains the functional confirmation.
