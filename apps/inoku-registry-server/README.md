# Inoku AV1 Username Registry

This application is published once on AV1 using AV1's retained `hostkey.cfg` identity. It must not be republished independently by each LifeDrive household: the single program identity is part of the deterministic username namespace.

`username_register` normalizes a DNS-safe username and derives its MID with fixed parameters:

```text
MMCreate(av1ProgramSid, "", "inoku.username/v1", username, 2, 0x07276704)
```

It also derives a reverse binding MID from the submitted LifeDrive app MID using the fixed extension `inoku.app-binding/v1`. This makes the registry one-to-one: a username cannot name two apps, and an app MID cannot acquire two usernames. Repeating the same pair is idempotent; any different pairing is rejected. Both deterministic records are committed locally on AV1 with `MMBackup` but are never published or provided. Their `last` values are private control-plane state; only the resulting domain resolution is public.

An availability check may create the deterministic username MiMei as a side effect of `MMCreate`, but that empty MiMei is not a reservation. Existence is established only when the fixed `inoku.username` key contains a committed record. Repeated checks therefore remain read-only in registry semantics and cannot poison the later reservation.

Only a caller with the same UID as the registry application author may check or reserve a name. The `register-username.sh` operator command must therefore run as AV1's program user from the Leither work directory containing the protected `hostkey.cfg`. It serializes registrations, reserves the name for the supplied LifeDrive app MID, then runs `Leither mimei setdomain <app-mid> <username>.lepan.org` without `-k`, intentionally using AV1's retained node identity. A reservation retry for the same app MID is idempotent, so a transient domain-binding failure can be retried safely.

Usage after the registry application has been published and its MID saved in `inokuRegistry.appid`:

```text
./register-username.sh <username> <lifedrive-app-mid>

# Read-only availability check
./register-username.sh --check <username>
```

The household node never receives AV1's key. Its local Leither device-key grant is created independently before this public-address step, so loss of internet or AV1 does not block the local drive. The registered username is a public address label, not a login credential.

## Binding a domain by hand

`register-username.sh` reserves the name and binds the domain in one step, and is
the normal path. The binding itself is a single Leither command, which is what to
run when a name is already reserved but its domain resolution is missing or wrong:

```text
# On AV1, as the registry program user, from the Leither work directory that
# holds the protected hostkey.cfg
cd /srv/inoku-registry
./Leither mimei setdomain <app-mid> <name>.lepan.org
```

Run it without `-k`, so the binding is made under AV1's retained node identity like
the scripted path. Binding the same pair again is idempotent.

Used on its own this only sets domain resolution. It does not create the
deterministic username and reverse-binding records, so a name bound this way is
absent from the registry's one-to-one namespace and can later be reserved for a
different app MID. Reserve through `register-username.sh` first, and keep the bare
command for repairing a binding whose reservation already exists.

Verify against AV1's Leither directly, which answers without involving DNS, the
CDN or the reverse proxy:

```text
curl -sS -o /dev/null -w '%{http_code}\n' -H 'Host: <name>.lepan.org' http://127.0.0.1:4801/
```

`200` means the app MID is bound and serving. `404` means Leither has no binding for
that name, whatever the public URL appears to do. A household owner reporting that
their address shows someone else's page is usually one of these two faults, and the
check above separates them: an unbound name is a missing `setdomain`, while a bound
name that still fails publicly is a reverse-proxy fault. AV1's proxy must pass
`lepan.org` and `*.lepan.org` to Leither with the original `Host` header, exactly as it
does for the other live Leither domain families. It must never redirect them --
Make sure `lepan.org` is not in the retired-domain redirect list; such a redirect
would send every LifeDrive owner to the demo site instead of their own drive.

## SSH installer registration gateway

`server.js` is a narrow HTTP gateway for the household node's SSH setup command. `POST /v1/usernames/check` performs a rate-limited, read-only availability check for a DNS-safe username. `POST /v1/usernames/register` accepts that username and a published LifeDrive app MID; it rechecks while reserving, then binds the domain. Both operations run as AV1's dedicated program user. The protected `hostkey.cfg` remains in that user's Leither work directory and is never returned or copied to a household node.

The operator helper resolves Node through `INOKU_REGISTRY_NODE_PATH`, the service `PATH`, or an NVM installation in the operating-system account's real home directory. It therefore does not rely on an interactive profile or on the Leither work directory being located under that home directory.

The safe listener default is `127.0.0.1:8020`; expose it through AV1's TLS reverse proxy. Configure:

```text
INOKU_REGISTRY_WORKDIR=/srv/inoku-registry
```

Self-service registration is the default because a LifeDrive owner has no account or shell access on the developer-operated AV1 console. The public endpoint is first-claim, rate-limited, restricted to one validated `lepan.org` label and one published app MID, and serialized with the final deterministic forward-and-reverse uniqueness checks. It returns availability or the resulting domain but never exposes the stored username/AppID pair or either private record MID. It cannot accept a domain suffix, Leither command, key path, or any AV1 credential. The app MID is public and is not treated as a credential. This simple phase does not cryptographically prove publisher-key possession; registering immediately after first publication narrows the remaining pre-registration race, while the LifeDrive owner login independently prevents an alias from reading or mutating drive data.

An operator may set `INOKU_REGISTRY_REQUIRE_ENROLLMENT=1` for a private or managed deployment. That optional mode supports one-time codes from `issue-enrollment-code.js` or `INOKU_REGISTRY_ENROLLMENT_SECRET`; it is not used by ordinary Inoku self-service signup. `INOKU_REGISTRY_ALLOW_OPEN_REGISTRATION=1` remains a compatibility override for older deployments.

AV1 should terminate HTTPS, limit request body size, overwrite (rather than append untrusted values to) `X-Forwarded-For`, and forward only `/v1/usernames/check` and `/v1/usernames/register` to this process. The public endpoint grants no general Leither operation: its only mutation authority is reserving one deterministic username and binding that name to the supplied published LifeDrive app MID.
