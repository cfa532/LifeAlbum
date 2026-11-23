# After a release: nodes, direct APK and store submissions

How to put a built release in front of users once the installer release described in
[LIFEDRIVE_NPM_INSTALLER_RELEASE.md](LIFEDRIVE_NPM_INSTALLER_RELEASE.md) is verified.
This file is the procedure. Store history is in `LEPAN_STORE_RELEASE_2026-10-01.md`
and `LEPAN_STORE_UPLOAD_2026-10-18.md`; the latest verified package/node deployment
is recorded in [the November 23 record](LEPAN_DEPLOYMENT_2026-11-23.md), including
minipc's verified 0.7.98 upgrade and gen8's deferral during existing garbage collection.

## Rules that apply to every step

- **Public actions need the owner's explicit request**: submitting to Google Play or
  Apple, cancelling a submission, publishing the direct APK. Show new public text (release
  notes) before sending it. State plainly what an action costs, such as cancelling an
  Apple submission losing its place in the queue.
- **Legal declarations belong to the owner.** Apple's export-compliance answer is the
  owner's to give. Do not choose it. Report what the code does and ask.
- **Never handle secrets.** The upload key's passphrase, Apple and Google sign-ins and
  npm one-time codes are typed by the owner. Run signing in the owner's own terminal and
  let them type the passphrase; sign-in pages and security-key prompts are theirs.
- **Commit and push only when asked.** Artifacts and logs stay outside the repository
  (`/private/tmp`).
- **Verify against the store, not against the click.** "Submitted" means the store's own
  page says Waiting for Review or Changes in review, with the submission ID recorded.

## 1. Upgrading nodes

There are four separate delivery steps, in this order:

1. Build and audit the tagged bundle staged in the private release's
   `installer-input.tar.gz` asset, including its checksum and allowlist.
2. Publish that release's shared `lifeDrive` application from the publishing
   node; confirm both its explicit version and `last` are active.
3. Complete public installer and npm publication, then verify the actual npm
   tarball download. Both release workflows require the shared app's manifest,
   backend and web bundle to match before making the release available to users.
4. Run the pinned installer on the requested household nodes to install scripts
   and the matching native identity service. Verify each running service.

A household installer **only syncs** the shared app, even on a node that holds a
publishing identity. It does not publish newly installed application code.
Browser assets may synchronize before the native identity service is updated.
An npm success, a `mimei sync` success, or a newer local source directory does
not establish that all three delivery steps succeeded.

### 1.1 Node roles and access

| Node | Role | Leither root | Loopback app port |
|---|---|---|---|
| minipc | Holds the retained shared-app publishing identity; run its existing publisher script | `~/tweet` | `8088` |
| gen8 | Household node and original publication node; upgrades sync the shared app | Discover from the running process; observed `/mnt/6T2/demo` on November 2, 2026 | `8002` |
| AV1 | Serves the public web entry; shared app syncs automatically | Existing AV1 installation | `4801` |

These paths and ports are observations, not deployment defaults. Use configured
`ssh minipc` and `ssh gen8` first. Discover the current Leither root before each
operation, canonicalize it, and verify the node identity on its loopback port.
On gen8, `/mnt/2T3/demo` currently resolves to `/mnt/6T2/demo`; do not rely on
that compatibility path remaining available.

On Linux, find the running Leither process without reading node keys:

```bash
LIFEDRIVE_RUNNING_PIDS=$(ps -axww -o pid=,comm= | awk '{pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")} $0 == "Leither" || $0 ~ /\/Leither$/ {print pid}')
LIFEDRIVE_NODE_ROOT=""
while IFS= read -r LIFEDRIVE_RUNNING_PID; do
  [[ "$LIFEDRIVE_RUNNING_PID" =~ ^[0-9]+$ ]] || continue
  LIFEDRIVE_CANDIDATE_ROOT=$(readlink -f "/proc/$LIFEDRIVE_RUNNING_PID/cwd") || continue
  [[ -x "$LIFEDRIVE_CANDIDATE_ROOT/Leither" ]] || continue
  if [[ -n "$LIFEDRIVE_NODE_ROOT" && "$LIFEDRIVE_NODE_ROOT" != "$LIFEDRIVE_CANDIDATE_ROOT" ]]; then
    echo "Multiple node directories found; select the intended node explicitly." >&2
    exit 1
  fi
  LIFEDRIVE_NODE_ROOT="$LIFEDRIVE_CANDIDATE_ROOT"
done <<< "$LIFEDRIVE_RUNNING_PIDS"
[[ -n "$LIFEDRIVE_NODE_ROOT" ]] || { echo "Could not discover the running node directory." >&2; exit 1; }
printf 'Leither directory: %s\n' "$LIFEDRIVE_NODE_ROOT"
```

Read only `ServicePort` from `SystemVars.json` (or `systemvars.json`) and verify
the expected public node ID through loopback health before mutation; never
print the complete node configuration. On macOS use the running process's
working directory from `lsof -a -p <pid> -d cwd -Fn` and canonicalize it with
`cd <directory> && pwd -P`. If inspection is unavailable, stop rather than guess.

For gen8's public fallback, resolve `gen8.leither.uk` again and use port 220 with
`HostKeyAlias='[gen8.leither.uk]:220'`; do not rely on an old public IP.

Non-interactive SSH may omit nvm from `PATH`. Use the node's installed Node.js
version, for example `PATH=$HOME/.nvm/versions/node/<version>/bin:$PATH`
(observed on gen8, November 7, 2026: `v26.12.1`; without it `npx` is not found
and the installer exits 127 before doing anything).
Never print node configuration, device identities, publisher keys or sessions
to discover these paths.

The shared application MID is `FKI2uZtAp6ZjUeecxQ4PvBq4bvK`. `provide` advertises
an existing copy; `publish` announces a committed application version under its
publishing identity. gen8's original publication on October 18 was a historical
bootstrap step, not a reason to republish new code independently on every node.

### 1.1a Public upload staging on gen8

New public uploads into catalog-backed drives stage on the ext4 volume mounted
at `/mnt/2T3` (observed as `/dev/sdd1`). The identity service syncs each chunk
there and Leither imports the completed file into its existing storage. The
identity journal stays in its configured state directory. An existing transfer
keeps the staging location recorded when it started, including any older
scratch MiMei it is still using.

To recreate the staging directory, confirm the intended ext4 volume is mounted
and has space for the node's concurrent uploads. Both services run as `pi` on
gen8. On a fresh setup, run the following as root.

```bash
test "$(findmnt -n -o FSTYPE --mountpoint /mnt/2T3)" = ext4 || exit 1
install -d -o root -g root -m 0755 /mnt/2T3/.lifedrive-ingress
install -d -o pi -g pi -m 0700 /mnt/2T3/.lifedrive-ingress/link
chattr +i /mnt/2T3/.lifedrive-ingress
```

The immutable parent protects the staging directory from replacement under the
writable mount root. The `link` directory remains writable by `pi`.

Add this setting to the existing `/etc/lifedrive/identity.json` and retain
`root:pi` ownership and mode `0640`.

```json
"link_upload_spool": "/mnt/2T3/.lifedrive-ingress/link"
```

Create `/etc/systemd/system/lifedrive-identity.service.d/30-link-upload-spool.conf`
with the following contents so the volume is mounted before identity starts.

```ini
[Unit]
RequiresMountsFor=/mnt/2T3
```

When applying the setup during a maintenance window, reload systemd and restart
`lifedrive-identity.service`. Verify the node ID in the response from
`http://127.0.0.1:4811/health`, the spool mount with `findmnt -T`, and the
mount dependency with `systemctl show lifedrive-identity.service -p RequiresMountsFor`.
For a transfer check, use a disposable upload and confirm that the stage grows
on ext4. The [direct HTTPS download listener](LEPAN_GEN8_DOWNLOAD_HTTPS.md) uses
its existing TLS and relay configuration.

### 1.2 Publish the shared application on minipc

Use the **verified tagged release bundle**, not the current development checkout.
For a new release, retrieve it from the private staging asset before public/npm
publication; see the [release activation gate](LIFEDRIVE_NPM_INSTALLER_RELEASE.md#5-normal-automated-release).
If other work appears while CI builds, keep it out of publication. Compare the
bundle SHA-256 to its checksum (and public asset digest when already public), inspect the complete
allowlist, and confirm its manifest and Go version match the release. The bundle
contains `lifeDrive/` and `identity/`; only `lifeDrive/` is application code.
Do not publish `identity/` or copy credentials into either directory.

Transfer the audited bundle to minipc and recheck its SHA-256 there. On minipc,
using an operator-owned temporary directory and replacing the example version:

```bash
umask 077
LIFEDRIVE_VERSION="0.7.76"
# Set LIFEDRIVE_NODE_ROOT using the process discovery above and verify its node ID.
: "${LIFEDRIVE_NODE_ROOT:?Discover and verify the publishing node directory first}"
LIFEDRIVE_BUNDLE="/tmp/lifedrive-publish-$LIFEDRIVE_VERSION.tar.gz"
LIFEDRIVE_PUBLISH_WORK="$(mktemp -d /tmp/lifedrive-publish.XXXXXX)"
sha256sum "$LIFEDRIVE_BUNDLE"  # must equal the previously verified release digest
# Continue only after the digest matches and the complete listing was audited.
tar -xzf "$LIFEDRIVE_BUNDLE" -C "$LIFEDRIVE_PUBLISH_WORK" lifeDrive
mkdir -p "$LIFEDRIVE_NODE_ROOT/deploy-backups"
LIFEDRIVE_APP_BACKUP="$(mktemp -d "$LIFEDRIVE_NODE_ROOT/deploy-backups/lifedrive-publisher.XXXXXX")"
cp -a "$LIFEDRIVE_NODE_ROOT/lifeDrive" "$LIFEDRIVE_APP_BACKUP/"
cp -a "$LIFEDRIVE_PUBLISH_WORK/lifeDrive/." "$LIFEDRIVE_NODE_ROOT/lifeDrive/"
LIFEDRIVE_PUBLISH_LOG="$(mktemp /tmp/lifedrive-publication.XXXXXX.log)"
if bash "$LIFEDRIVE_NODE_ROOT/lifeDrive.sh" > "$LIFEDRIVE_PUBLISH_LOG" 2>&1; then
  echo "Publisher command exited zero; verify activation next."
else
  echo "Publication failed; diagnose the private log before proceeding."
fi
```

Before copying, confirm the existing `lifeDrive.appid` is the shared MID. After
extraction, confirm `lifeDrive/lifedrive-release.json` has the expected version
and the payload excludes `lifeDrive.sh`. Keep the existing publishing script
**beside** the app directory. It resolves the retained identity locally and
checks the App MID before upload and again after backup. Never supply or copy a
publisher key as part of a household upgrade.

Require upload, backup and `mimei publish` to succeed. An upload to `cur` without
a backup advancing `last` is not deployed. Read `mimei show --mid <app> --json`
to record the actual committed version; do not hardcode a previous version.
Check that the local and advertised network `last` agree. Then verify the new
explicit-version manifest and health, and finally `last`, as in section 1.5.
Allow Leither's cache to refresh without restarting its shared service.

Publisher output can contain credentials. Inspect only allowlisted status lines
or diagnose it privately without displaying credentials, then `shred -u` the raw
log. Keep the application backup on the node for operator recovery.

### 1.3 Run the pinned installer on household nodes

After shared-app activation, run on each requested node from its existing
Leither root or supply `--leither-root` explicitly:

```bash
npx --yes @inoku/lepan@<version> --upgrade
```

Use the matching npm version. Never use `@inoku/lifedrive@latest`; that package
stopped at 0.7.57. Do not issue replacement device identities during an ordinary
upgrade. Existing users, device keys and data must remain intact.

The installer first synchronizes the shared app and verifies the candidate's
manifest and backend while existing app files and the running identity service
remain intact. Only a ready candidate proceeds to file replacement and restart
of **only** the identity service. It must exit zero and report
`LePan <version> is active`. Confirm that
the identity service is ready and that its running executable matches the
release. Merely copying a new binary without restarting that identity process
leaves old native operations running. **Never restart Leither** for this step.

Keep raw upgrade output private; an identity block can contain a private key.
For an automated Linux run, use this pattern with actual version/root values:

```bash
umask 077
LIFEDRIVE_UPGRADE_LOG="$(mktemp /tmp/lifedrive-upgrade.XXXXXX.log)"
if npx --yes @inoku/lepan@<version> --upgrade --leither-root <existing-root> \
    > "$LIFEDRIVE_UPGRADE_LOG" 2>&1; then
  echo "Installer exited zero."
else
  echo "Installer failed; inspect only safe status lines or diagnose privately."
fi
awk '/^LePan [0-9.]+ is active[.] Existing users and device keys were preserved[.]$/ || /^Node: / {print}' "$LIFEDRIVE_UPGRADE_LOG"
# After any private diagnosis is complete:
shred -u "$LIFEDRIVE_UPGRADE_LOG"
```

If installed files are newer than the published app, stop the node-upgrade
sequence and finish section 1.2. Then rerun the same pinned installer. Do not
republish npm, remove application versions, change the source tag, or hand a
household node the publishing key.

Releases up to 0.7.92 compared the identity unit's paths as text. gen8's unit runs
from `/home/pi/demo`, a symlink to its Leither root `/mnt/6T2/demo`, so the 0.7.92
installer installed and synced everything, then stopped with "The identity service does
not match this installation" without restarting the service. In that case confirm the
installed binary equals the release's, then `sudo systemctl restart lifedrive-identity`
and run section 1.5. Later releases compare real paths.

### 1.3a gen8's upgrade stalls while "Synchronizing the published LePan application"

On October 19, 2026 gen8's installer sat at `MiMeiSync` for over 20 minutes (and its first
attempt failed). Leither logged `pin add retry ... network no-data timeout` and connection
resets to minipc: gen8 pulls the new app from minipc, and that path (China to Taiwan) ran at
about 27 KB/s (1.6 MB in 60 s), while the same file came from AV1 (Hong Kong, 47.245.61.67:4801,
which already held the new version) at about 8.7 MB/s. Measure before waiting:

```bash
# on gen8, with any CID of the app, for example the Android update package in lifedrive-release.json
curl -q --noproxy '*' -s -m 20 -o /dev/null -w '%{speed_download} B/s\n' http://<peer>:<port>/ipfs/<cid>
```

If minipc is slow and AV1 serves the new version (`:last/lifedrive-release.json`), sync from
AV1 first, then run the pinned installer, which finds the app already present:

```bash
./Leither mimei sync --mid FKI2uZtAp6ZjUeecxQ4PvBq4bvK -s 12D3KooWB67gACFHg8wZ3a71SzjNCRGdPyezJ7o31SexzZYumHdh
```

(`-s` names the data source peer; `mimei findprovs --mid <app>` lists peer IDs.) Stop only a
stalled `Leither mimei sync` child, never the service. Pin retries do eventually finish, so a
long wait is slow rather than wedged, but there is nothing to gain by waiting on the slow path.

### 1.4 Verified offline installer fallback

If a node's npm connection stalls but the exact tarball has already downloaded
and passed integrity checks elsewhere:

On gen8, the simpler cache-based path was also verified after 0.7.76: add the
audited tarball to npm's cache, then run the normal package by its pinned version
with `--offline`. It completed with exit zero and the active-version confirmation.
After verifying the tarball's digest on the target and confirming no other
installer is running:

```bash
npm cache add /tmp/inoku-lepan-0.7.76-verified.tgz --offline --audit=false --fund=false
npm_config_audit=false npm_config_fund=false \
  npx --offline --yes @inoku/lepan@0.7.76 --upgrade
```

Capture the upgrade's raw output privately as in section 1.3. This requires the
exact package metadata and dependency tarballs to be cached too. If npm returns
`ENOTCACHED`, do not treat that as an activation failure or change the release;
use the fully verified package/cached-module fallback below. The unqualified
online command may still wait on registry requests even when LePan itself is
healthy; `--offline` avoids those requests for this already-cached version.

1. Transfer that **same npm tarball**, not a branch archive or a different build.
   Record its SHA-256 and verify it again on the target. Also verify its original
   npm SHA-512 integrity and bundled archive checksum.
2. Confirm the stalled process is still downloading and has not launched the
   installer. Identify the exact process by PID and full expected invocation;
   stop only that process. Do not run two installers concurrently or kill a
   node/service process. If installation has started, wait for it or diagnose
   its current phase before attempting a replacement run.
3. Extract the audited package into a fresh private temporary directory. Use
   the node's installed Node.js and cached dependencies matching the package's
   `package.json`. For 0.7.76, `qrcode` was exactly `1.5.4`; an existing npx cache
   contained it and its transitive dependencies. Validate the versions and
   module loading; do not guess a dependency path or fetch unverified replacements.
4. Run the package's own launcher with the same upgrade arguments. For example,
   after setting these paths to the verified package and matching cache:

   ```bash
   NODE_PATH="$LIFEDRIVE_CACHED_MODULES" \
     node "$LIFEDRIVE_OFFLINE_WORK/package/bin/lifedrive.js" \
     --upgrade --leither-root <existing-root>
   ```

5. Capture/filter/shred the output as in section 1.3. Require the offline command
   to exit zero and all checks in section 1.5 to pass. Record the failed online
   attempt separately from the successful offline activation.

This executes the identical installer payload; it does not publish npm from a
developer machine or create a replacement release. If the exact dependencies
are unavailable, resolve the registry connection or obtain verified dependencies
before continuing. Do not claim success from transfer or extraction alone.

### 1.5 Final activation checks

Use the actual committed application version recorded during publication in
place of `<app-version>`, and the installation's service port:

```bash
./Leither mimei show --mid FKI2uZtAp6ZjUeecxQ4PvBq4bvK --json
./Leither mimei isprovider --mid FKI2uZtAp6ZjUeecxQ4PvBq4bvK --json
curl -q --noproxy '*' -fsS --max-time 25 \
  'http://127.0.0.1:<port>/mm/FKI2uZtAp6ZjUeecxQ4PvBq4bvK:<app-version>/lifedrive-release.json'
curl -q --noproxy '*' -fsS --max-time 25 \
  'http://127.0.0.1:<port>/entry?aid=FKI2uZtAp6ZjUeecxQ4PvBq4bvK&ver=<app-version>&entry=health'
```

Repeat the manifest/health reads with `last`. Require the expected manifest
`version`, health `server_version`, and successful interpreter loading. Compare
the SHA-256 of served `:last/lifedrive.js` with the audited release's web bundle
on minipc, gen8 and the public endpoint. For the public manifest, use the direct
application route:

```text
http://drive.lepan.org/mm/FKI2uZtAp6ZjUeecxQ4PvBq4bvK:last/lifedrive-release.json
```

The domain root can return Leither's bootstrap page; receiving HTML there is not
a release-manifest check. AV1's shared app normally syncs automatically. Native
identity-service upgrades on AV1, if requested, are separate from that app sync.

On each upgraded Linux node:

```bash
systemctl is-active lifedrive-identity
curl -q --noproxy '*' -fsS --max-time 10 http://127.0.0.1:4811/health
LIFEDRIVE_IDENTITY_PID="$(systemctl show lifedrive-identity --property=MainPID --value)"
cmp -s <existing-root>/lifedrive-identity/lifedrive-identity-linux-amd64 \
  "/proc/$LIFEDRIVE_IDENTITY_PID/exe"
sha256sum <existing-root>/lifedrive-identity/lifedrive-identity-linux-amd64
```

Require the installed binary hash to equal the matching binary in the audited
release archive; select the architecture actually installed. The running-process
comparison must also succeed. Use the configured service identity/privileges if
`/proc` access is restricted; do not silently skip this verification.

`curl -q --noproxy '*'` matters for loopback checks: gen8's personal `.curlrc`
binds requests to a VPN interface. Bypass that setting for these checks without
changing the user's networking configuration.

Only then hand off the version, npm `latest` status, pinned upgrade command,
public release link, nodes verified, and remaining limitations. Preserve and
identify unrelated working-tree changes rather than cleaning them for the
handoff. Runtime readiness and checksum checks do not mean file-copy behavior
was exercised against real user data; do not claim that without evidence.

## 2. A web-client change without a release

The browser client is the published application. Its page is served by Leither:
`drive.lepan.org` is bound to the application and nginx on AV1 proxies it to AV1's Leither
(`docs/LIFEDRIVE_REACHING_A_NODE.md`). There is no static copy to update.

1. `npm run build:vue`.
2. Discover and verify minipc's current `LIFEDRIVE_NODE_ROOT` as in section 1.1.
   Back up and copy `dist/lifedrive-web/*` (every file the build changed: the page's styles are in
   `index.html`, the views are their own `.js` files) into `$LIFEDRIVE_NODE_ROOT/lifeDrive/`, then
   `bash "$LIFEDRIVE_NODE_ROOT/lifeDrive.sh"`. Commit and push the source first, or say the published app is ahead
   of `origin/main`.
3. **Publishing on minipc is the whole job.** minipc hosts the app, and every other provider node
   (gen8, AV1) picks the new version up by itself, and the browsers and phones that load the app get
   it from there. Do not run a manual `mimei sync` on the others or wait on them. A node on a slow
   link (gen8 reaches minipc at about 27 KB/s) can take a while, which is normal; nothing needs
   doing. Verify on minipc only (`:last/lifedrive-release.json` and the changed file's checksum).

The sync-from-AV1 trick in 1.3a is for the node *installer*, which waits on the sync before it
restarts anything; it is not part of a web-only change.

No npm release, no tag and no node upgrade are needed for a web-only change, and none of them restarts
a node, so a running upload or download is not interrupted. (A release is needed only when the identity
service, the MApp's Go code or the installer changes; the version in the manifest stays as it is.)

## 3. The direct Android APK (in-app update)

The `direct` flavor updates itself from the published package MiMei; the `googlePlay`
flavor has no updater. Clients only offer a greater `versionCode`.

1. `./gradlew :app:assembleDirectRelease`, then `zipalign -p -f 4` and `apksigner sign`
   with `~/.android/debug.keystore` (the certificate the installed app uses). Confirm the
   certificate SHA-256 `94d9a7dc…268901`.
2. Discover and verify minipc's current `LIFEDRIVE_NODE_ROOT` as in section 1.1.
   Copy the APK to `$LIFEDRIVE_NODE_ROOT/lifeDrive.android-update.apk` (keep the previous
   one), then run `./Leither ipfs add lifeDrive.android-update.apk` from that root and note the CID.
3. In `$LIFEDRIVE_NODE_ROOT/lifeDrive/lifedrive-release.json` (back it up) set `androidUpdate.size`,
   `sha256` and `cid`; run `bash "$LIFEDRIVE_NODE_ROOT/lifeDrive.sh"`; then request
   `/entry?aid=<app>&ver=last&entry=android_update_publish` on the node until it returns
   `published: true`. Advertise the package with
   `./Leither mimei provide --mid <package MiMei>` on the publishing node.
4. Verify `android_update_info` advertises the new size and checksum, and that the file
   downloaded from `/mm/<package MiMei>` is byte-for-byte the signed APK. Also require
   `android_update_providers&package_id=<package MiMei>` to return a reachable public
   provider. `android_update_publish` can take over a minute and the app answers "app busy"
   while it runs, so use a long client timeout and do not retry during it. A successful package publication alone can leave the provider list empty,
   which prevents the Android client from offering the update.
5. Same `versionCode` is a refresh: installed copies are not offered it. Raise
   `versionCode` in `app/build.gradle.kts` to push an update.
6. Put the same size, SHA-256 and CID in `apps/inoku-web-demo/public/lifedrive-release.json`
   and the server README, or the next installer release republishes the old APK.

7. Publish the same signed APK for website downloads. `lepan.org/download/LePan.apk` (and
   `/download/android`) streams it through Cloudflare from the fixed-tag GitHub release
   `lepan-android` in `cfa532/lifedrive-installer`, asset name `LePan-android.apk`:

   ```bash
   cp <signed.apk> LePan-android.apk
   # First time only; never mark this release latest, or installer downloads and the
   # Shanghai mirror would resolve to it:
   gh release create lepan-android LePan-android.apk --repo cfa532/lifedrive-installer \
     --title "LePan for Android (direct)" --notes "Direct-flavor APK served at lepan.org/download/LePan.apk" --latest=false
   # Every later update:
   gh release upload lepan-android LePan-android.apk --clobber --repo cfa532/lifedrive-installer
   ```

   Cloudflare caches the file for five minutes. Check `curl -sI https://lepan.org/download/LePan.apk`
   for `application/vnd.android.package-archive` and the new size.

## 4. Google Play

The production track and signing identity are in the dated log.

1. Pick a `versionCode` above the last one in Play (the `googlePlay` flavor overrides the
   direct code). Check the Console's Production page for the live release.
2. `./gradlew :app:bundleGooglePlayRelease`; copy the unsigned `.aab` out of the repo.
3. Sign with the upload key. The key is the Fireshare / Thomas Hugo certificate
   (`Tweet/tweet_keystore.jks`, alias `key0`). The **owner** runs, in their terminal:

   ```bash
   jarsigner -keystore ~/Documents/GitHub/Tweet/tweet_keystore.jks -sigalg SHA256withRSA \
     -digestalg SHA-256 -signedjar <signed.aab> <unsigned.aab> key0
   ```

   then `keytool -printcert -jarfile <signed.aab>` must show the same SHA-256 as the live
   bundle before anything is uploaded. A different certificate means the wrong key.
4. Play Console, Test and release, Production, Create new release. Upload the signed bundle
   (the browser tool needs the file under 10 MB, inside a folder the session may read).
   The release name fills in. Release notes go in `<en-US>`, `<zh-CN>`, `<zh-HK>`,
   `<zh-TW>` blocks; write only what the Android commits support.
5. Next, read the warnings (missing native debug symbols is the known, non-blocking one),
   then Save. The change waits in Publishing overview. After the owner's go-ahead press
   **Submit 1 change for review** and confirm. Quick checks take up to about fourteen
   minutes; the page then reads Changes in review.

## 5. Apple App Store

1. Marketing version changes only for a new version. The build number must be new on the app
   and all three extensions: `sed -i '' 's/CURRENT_PROJECT_VERSION = N;/CURRENT_PROJECT_VERSION = N+1;/'`
   on `apps/lifedrive-ios/LifeDrive.xcodeproj/project.pbxproj`.
2. Archive:

   ```bash
   apps/lifedrive-ios/install-mobilevlckit.sh
   xcodebuild -project apps/lifedrive-ios/LifeDrive.xcodeproj -scheme LifeDrive -configuration Release \
     -destination 'generic/platform=iOS' -archivePath /private/tmp/LePan-store-<ver>-<build>.xcarchive \
     -allowProvisioningUpdates archive
   ```

   Check the app and the three extensions all read the new version and build.
3. Upload with `xcodebuild -exportArchive ... -allowProvisioningUpdates` and an
   `ExportOptions.plist` of `method=app-store-connect`, `destination=upload`,
   `teamID=96LBXG78A7`, `signingStyle=automatic`, `uploadSymbols=true`,
   `manageAppVersionAndBuildNumber=false`. It uses the Apple account signed in to Xcode and
   ends with "Upload succeeded". Processing takes fifteen to thirty minutes; the build
   shows in TestFlight as Processing, then Ready to Submit.

   Run it under a **system-first PATH**:

   ```bash
   PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild -exportArchive …
   ```

   Xcode's ipa step invokes `/usr/bin/rsync` (Apple's openrsync) by absolute path, and
   openrsync spawns its server through `PATH`. With Homebrew's rsync first, the server
   rejects Apple's `--extended-attributes` extension and the export dies with
   `exportArchive Copy failed` (diagnosed 2026-11-12; build 124 was uploaded without
   symbols because of it). A system-first PATH makes both rsync ends openrsync and the
   symbol staging succeeds.
4. **Export compliance.** `ITSAppUsesNonExemptEncryption = false` is in the app's
   `Info.plist`, so builds from 59 on skip the question. The app uses encryption only
   through Apple's frameworks (CryptoKit, Security, URLSession) and bundles no
   cryptographic library; revisit the key if one is ever added. If a build still shows
   Missing Compliance, the owner answers; choosing "standard algorithms" would require
   export documentation because the app is available in France.
5. App Store Connect needs the owner signed in (password, passkey or two-factor). Use a
   fresh browser tab: a page with unsaved changes blocks navigation with a "Leave site?"
   prompt. A newly created version starts with an **empty review attachment**, although
   the notes carry over and point reviewers at it. Check it before submitting: the owner
   attaches `LePan-App-Review-Access.zip`, rebuilt if needed from
   `/root/lepan-review/LePan-Store-Review.identity.json` on AV1 and
   `LEPAN_APP_REVIEW_INSTRUCTIONS.txt`. Keep the zip outside the repository and delete it after.
6. If an earlier build is **Waiting for Review**, cancelling it is the only way to submit
   another, and it loses its place in the queue. Do it only on the owner's say-so, and not
   before the replacement is Ready to Submit. After cancelling, the version is editable
   ("Developer Rejected"): remove the old build, Add Build, choose the new one, add the new
   "What's New" items at the top of each language's notes (English, Simplified and
   Traditional Chinese), Save, Add for Review, then Submit for Review.
7. Confirm on the App Review page: the version and build, Waiting for Review, the date, and
   the submission ID. Record them in the dated log.

### 5.1 The distribution certificate and the iOS filing

The iOS App filing (备案) records the bundle ID and the **App Store distribution**
certificate: its SHA-1 and public key. Never the Apple Development certificate, which only
signs debug installs.

Since 2026-10-23 the production identity is `Apple Distribution: Chao Fang
(96LBXG78A7)`, SHA-1 `FBE859ADD859DD1819CD82C9C74E09375C908150`, valid 2026-10-22 to
2027-10-22. The previous identity, `0DEF31C6…`, is the portal's **Distribution Managed**
certificate: it cannot be downloaded, its private key lives in Xcode Cloud, and Apple
rotates it automatically on 2027-03-13. A filing that names it expires without anyone
editing the project.

Renew before the printed expiry and amend the filing in the same pass. Values and a worked
example are in `LEPAN_STORE_UPLOAD_2026-10-23.md`.

**The archive is not distribution-signed, and that is expected.** Automatic signing pins
`Signing Certificate` to Apple Development, so `xcodebuild ... archive` produces
`get-task-allow=true` with an `iOS Team Provisioning Profile` even under
`-allowProvisioningUpdates`. Judge the exported `.ipa` instead: `-exportArchive` (or
Organizer → Distribute App) re-signs with the distribution identity and rebuilds the Store
profiles. Confirm `Apple Distribution` and `get-task-allow=false` on the export, then
upload.

## Where the facts live

- Procedure: this file. History and IDs: `LEPAN_STORE_RELEASE_2026-10-01.md`.
- China mainland Android stores (Xiaomi, Tencent, Huawei) and the App 备案:
  `LEPAN_CHINA_STORE_SUBMISSION.md`.
- Certificates, filing values and the 0.7.28 upload: `LEPAN_STORE_UPLOAD_2026-10-23.md`.
- npm package, workflows, trusted publishing: `LIFEDRIVE_NPM_INSTALLER_RELEASE.md`.
- How clients find a node and why `drive.lepan.org` is a Leither page:
  `LIFEDRIVE_REACHING_A_NODE.md`.
