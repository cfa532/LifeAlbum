# Inoku AV1 Username Registry

This application is published once on AV1 using AV1's retained `hostkey.cfg` identity. It must not be republished independently by each LifeDrive household: the single program identity is part of the deterministic username namespace.

`username_register` normalizes a DNS-safe username and derives its MID with fixed parameters:

```text
MMCreate(av1ProgramSid, "", "inoku.username/v1", username, 2, 0x07276704)
```

Like TweetBackendApp registration, it checks the resulting MID for provider information. Any provider rejects the new name. It inspects the raw provider structure so private and public providers both count, because a LAN-only provider still owns the name. A provider lookup failure rejects registration instead of treating the name as available.

Only a caller with the same UID as the registry application author may check or reserve a name. The `register-username.sh` operator command must therefore run as AV1's program user from the Leither work directory containing the protected `hostkey.cfg`. It serializes registrations, reserves the name for the supplied LifeDrive app MID, then runs `Leither mimei setdomain <app-mid> <username>.inoku.uk` without `-k`, intentionally using AV1's retained node identity. A reservation retry for the same app MID is idempotent, so a transient domain-binding failure can be retried safely.

Usage after the registry application has been published and its MID saved in `inokuRegistry.appid`:

```text
./register-username.sh <username> <lifedrive-app-mid>

# Read-only availability check
./register-username.sh --check <username>
```

The household node never receives AV1's key. Its local Leither username/password account is created independently before this public-address step, so loss of internet or AV1 does not block the local drive.

## SSH installer registration gateway

`server.js` is a narrow HTTP gateway for the household node's SSH setup command. `POST /v1/usernames/check` performs a rate-limited, read-only availability check for a DNS-safe username. `POST /v1/usernames/register` accepts that username, a published LifeDrive app MID, and an enrollment code; it rechecks while reserving, then binds the domain. Both operations run as AV1's dedicated program user. The protected `hostkey.cfg` remains in that user's Leither work directory and is never returned or copied to a household node.

The operator helper resolves Node through `INOKU_REGISTRY_NODE_PATH`, the service `PATH`, or an NVM installation in the operating-system account's real home directory. It therefore does not rely on an interactive profile or on the Leither work directory being located under that home directory.

The safe listener default is `127.0.0.1:8020`; expose it through AV1's TLS reverse proxy. Configure:

```text
INOKU_REGISTRY_WORKDIR=/srv/inoku-registry
INOKU_REGISTRY_ENROLLMENT_CODES_FILE=/srv/inoku-registry/enrollment-codes.sha256
```

Before provisioning an appliance, its administrator runs `node issue-enrollment-code.js`. The command prints the enrollment code once and stores only its SHA-256 digest with mode `0600`. Put the printed value into that appliance's `LIFEDRIVE_REGISTRATION_CODE` or supply it to the user. AV1 consumes the digest only after a successful username reservation, so each appliance code can register one address and a failed attempt can be retried safely. A secret-free receipt keyed by that digest makes a lost successful HTTP response idempotent for the same username and app MID.

The enrollment value may be preloaded into an appliance's `LIFEDRIVE_REGISTRATION_CODE`. A manually built server enters the code once in the SSH installer. The gateway rate-limits registrations and never logs the code. `INOKU_REGISTRY_ENROLLMENT_SECRET` remains available as a shared development fallback, but production provisioning should use single-use codes. An explicitly public registry is possible only by setting `INOKU_REGISTRY_ALLOW_OPEN_REGISTRATION=1`; that mode permits username squatting and is not the production default.

AV1 should terminate HTTPS, limit request body size, overwrite (rather than append untrusted values to) `X-Forwarded-For`, and forward only `/v1/usernames/check` and `/v1/usernames/register` to this process. The public endpoint grants no general Leither operation: its only mutation authority is reserving one deterministic username and binding that name to the supplied published LifeDrive app MID.
