# After a release: nodes, direct APK and store submissions

How to put a built release in front of users once the installer release described in
[LIFEDRIVE_NPM_INSTALLER_RELEASE.md](LIFEDRIVE_NPM_INSTALLER_RELEASE.md) is verified.
This file is the procedure. Store history is in `LEPAN_STORE_RELEASE_2026-10-01.md`
and `LEPAN_STORE_UPLOAD_2026-10-18.md`; the latest backend/web deployment is recorded
in `LEPAN_DEPLOYMENT_2026-10-18.md`.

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

Every new node must advertise the shared application after synchronization:

```bash
./Leither mimei provide --mid FKI2uZtAp6ZjUeecxQ4PvBq4bvK
```

The original node, gen8, must publish the shared application. This is a developer
operation, not a task for each installation:

```bash
./Leither mimei publish --mid FKI2uZtAp6ZjUeecxQ4PvBq4bvK
```

The owner confirmed completing this publication on gen8 on October 18, 2026.
Do not confuse `provide` on each node with publishing the application.

A node gets the application by syncing the published `lifeDrive` application, but its
installer-side files (identity service, scripts) update only through the installer:

```bash
npx --yes @inoku/lepan@<version> --upgrade
```

Run on the node, from a directory the user owns. Leither is never restarted by the installer.
On both MiniPC and gen8, the household upgrade restarts only the identity service
and verifies readiness. Both nodes have an active identity service as of October 18.

- **minipc** (holds the retained application publishing key): `ssh minipc` uses
  the configured public connection; `ksbox` was unreachable during the October 18
  deployment. The household installer only syncs the application; running its
  upgrade here does **not** publish a new application version. Before handing out
  a new upgrade command, verify the immutable release archive and checksum, back
  up `~/tweet/lifeDrive/`, and copy only that archive's `lifeDrive/` contents into
  the existing application directory. Run the existing `bash ~/tweet/lifeDrive.sh`
  beside it, which uses the retained publishing identity without copying or
  exposing its key. Confirm upload, backup, and publication succeed for the
  existing shared App MID, then check both the explicitly committed version and
  `last` before upgrading household nodes. Check
  `http://127.0.0.1:<ServicePort>/entry?aid=<app>&ver=last&entry=health` reports the new
  `server_version`.
- **gen8** (original application publication node): use the configured `ssh gen8`
  connection when available. For its public connection, resolve a fresh address
  first (`nslookup gen8.leither.uk`), then
  `ssh -p 220 -o HostKeyAlias='[gen8.leither.uk]:220' pi@<ip>`. `npx` is not on a
  non-interactive PATH there; Node is under nvm, so prefix
  `PATH=$HOME/.nvm/versions/node/<version>/bin:$PATH`. Leither root `/mnt/2T3/demo`.
  Loopback port 8002 served the active application during the October 18 verification;
  older observations that loopback failed do not describe the current node.
- **AV1** syncs by itself. Check `http://127.0.0.1:4801/mm/<aid>:last/lifedrive-release.json`.
- **The upgrade can print a device's private key** (the identity block). Send the output
  to a private file (`umask 077`), read it with the block filtered out
  (`awk '/block below/{skip=1;next} /This block contains/{skip=0} !skip'`), then `shred -u`
  it. A count of "private key" strings in the log is not a valid check.
- Allow Leither's cache a moment after a publish before reading `ver=last`.
- Verify `mimei isprovider --mid <app> --json` on installed nodes, the active
  `:last/lifedrive-release.json`, and matching served web-bundle checksums. A
  successful `mimei sync` alone does not establish that the active version changed.
- **Do not use the old package.** `@inoku/lifedrive` is frozen at 0.7.57 and the installer has
  no downgrade guard, so `@inoku/lifedrive@latest --upgrade` would downgrade a newer node.

## 2. A web-client change without a release

The browser client is the published application. Its page is served by Leither:
`drive.lepan.org` is bound to the application and nginx on AV1 proxies it to AV1's Leither
(`docs/LIFEDRIVE_REACHING_A_NODE.md`). There is no static copy to update.

1. `npm run build:vue`.
2. Back up and copy `dist/lifedrive-web/lifedrive.js` (and `index.html` if it changed) into
   `~/tweet/lifeDrive/` on minipc, then `bash ~/tweet/lifeDrive.sh`.
3. AV1 and the other nodes sync it. Compare the served file's checksum on minipc and AV1.

A staged bundle is ahead of `origin/main` until committed and released; say so.

## 3. The direct Android APK (in-app update)

The `direct` flavor updates itself from the published package MiMei; the `googlePlay`
flavor has no updater. Clients only offer a greater `versionCode`.

1. `./gradlew :app:assembleDirectRelease`, then `zipalign -p -f 4` and `apksigner sign`
   with `~/.android/debug.keystore` (the certificate the installed app uses). Confirm the
   certificate SHA-256 `94d9a7dc…268901`.
2. Copy the APK to minipc as `~/tweet/lifeDrive.android-update.apk` (keep the previous
   one), then `./Leither ipfs add lifeDrive.android-update.apk` and note the CID.
3. In `~/tweet/lifeDrive/lifedrive-release.json` (back it up) set `androidUpdate.size`,
   `sha256` and `cid`; run `bash ~/tweet/lifeDrive.sh`; then request
   `/entry?aid=<app>&ver=last&entry=android_update_publish` on the node until it returns
   `published: true`.
4. Verify `android_update_info` advertises the new size and checksum, and that the file
   downloaded from `/mm/<package MiMei>` is byte-for-byte the signed APK.
5. Same `versionCode` is a refresh: installed copies are not offered it. Raise
   `versionCode` in `app/build.gradle.kts` to push an update.
6. Put the same size, SHA-256 and CID in `apps/inoku-web-demo/public/lifedrive-release.json`
   and the server README, or the next installer release republishes the old APK.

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
4. **Export compliance.** `ITSAppUsesNonExemptEncryption = false` is in the app's
   `Info.plist`, so builds from 59 on skip the question. The app uses encryption only
   through Apple's frameworks (CryptoKit, Security, URLSession) and bundles no
   cryptographic library; revisit the key if one is ever added. If a build still shows
   Missing Compliance, the owner answers; choosing "standard algorithms" would require
   export documentation because the app is available in France.
5. App Store Connect needs the owner signed in (password, passkey or two-factor). Use a
   fresh browser tab: a page with unsaved changes blocks navigation with a "Leave site?"
   prompt.
6. If an earlier build is **Waiting for Review**, cancelling it is the only way to submit
   another, and it loses its place in the queue. Do it only on the owner's say-so, and not
   before the replacement is Ready to Submit. After cancelling, the version is editable
   ("Developer Rejected"): remove the old build, Add Build, choose the new one, add the new
   "What's New" items at the top of each language's notes (English, Simplified and
   Traditional Chinese), Save, Add for Review, then Submit for Review.
7. Confirm on the App Review page: the version and build, Waiting for Review, the date, and
   the submission ID. Record them in the dated log.

## Where the facts live

- Procedure: this file. History and IDs: `LEPAN_STORE_RELEASE_2026-10-01.md`.
- npm package, workflows, trusted publishing: `LIFEDRIVE_NPM_INSTALLER_RELEASE.md`.
- How clients find a node and why `drive.lepan.org` is a Leither page:
  `LIFEDRIVE_REACHING_A_NODE.md`.
