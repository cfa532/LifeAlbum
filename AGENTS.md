# LifeAlbum Agent Instructions

## User workflow preferences

- Do not ask for permission to read documents, source code, local files, or public web pages needed for the task. Routine read-only inspection and retrieval are already authorized. If an enforced sandbox blocks a read, explain that the restriction comes from the runtime rather than from AGENTS.md, and use existing permitted read tools when available.
- Work on the current branch unless the user explicitly asks otherwise. Do not create or switch branches by default.
- Discover each node's current Leither directory from its running process before maintenance. Canonicalize symlinks, verify the expected node identity, and reuse the discovered directory; do not hardcode historical mount paths. Let the installer discover the root unless selecting among multiple running nodes.
- Always build and install the Android `direct` flavor on the Mate30. Never install the `googlePlay` flavor on that device.
- Do not ask the user to review design documents, specifications, or implementation plans. After the user approves a direction or asks to proceed, continue through implementation and static review, then summarize the result.
- Do not run tests unless the user explicitly asks. Static checks, compilers, and production builds are allowed when needed to validate a release.
- Preserve unrelated user changes in a dirty worktree. Never discard or overwrite them to prepare a release.

## Public file transfer rules

- Send upload and download bytes directly between the client and the node that stores or receives the file. The cloud gateway may serve the share page, resolve the sender, and issue tickets. Keep file bytes off the gateway, AV1, and Cloudflare.
- Use the node's existing public Leither service port for file transfers. Do not open another public port for a download listener, upload endpoint, or transfer relay. Internal listeners may use other ports for local communication.
- Prefer direct HTTPS on the existing Leither port when the node supports it. Otherwise use direct HTTP on that port. If the direct route is unavailable, report the failure instead of sending file bytes through the cloud or another public port.
- The one exception is LifeDrive's HTTPS download port. On a node that has a TLS certificate for a DNS-only name (never a Cloudflare-proxied one), the identity service serves streamed download tickets, of any size and resumable, on TCP 8443, or another port the owner sets as `download_https_port` in the identity config when 8443 is taken or cannot be forwarded, (`apps/lifedrive-identity/download_relay.go`), and the node advertises its HTTPS origins in `lifeDrive.download-https.json` in the Leither directory. That port carries only `/lifedrive/download/<ticket>`. A node without a certificate opens no second port: its downloads use bounded reads over the Leither port, with folder ZIPs built in the browser (up to 4 GiB). HTTPS downloads for nodes without their own certificate are planned as a paid feature. LifeDrive does not use dTweet's tus-server on 8010.

## Leither and MiMei documentation

- General Leither/MiMei references and Leither-specific integration notes are maintained in `/Users/cfa532/Documents/GitHub/Leither/cfa532-docs/`; start with its `README.md`.
- Old `docs/LEITHER_AND_MIMEI.md` and Leither authentication-review paths contain relocation notices only. Read the central document and update it there; do not recreate local copies.

## What “deploy LifeDrive” means

Deploying the hosted Inoku demo and publishing an installable LifeDrive upgrade are separate operations.

- The hosted demo URL is only a browser demonstration. Publishing it does not update a user's Leither node.
- A user-installable LifeDrive deployment means publishing a new immutable version of `@inoku/lepan` and the matching assets in `cfa532/lifedrive-installer`.
- The user upgrades the node with `npx --yes @inoku/lepan@<version> --upgrade`.

Unless the user explicitly asks only for the hosted demo, a request such as “deploy it so I can upgrade LifeDrive” means complete the npm installer release described below.

## Authoritative release sources

- Private source repository: `cfa532/LifeAlbum`
- Public distribution repository: `cfa532/lifedrive-installer`
- npm package: `@inoku/lepan`
- Private release workflow: `.github/workflows/lifedrive-release.yml`
- Public npm workflow template: `apps/lifedrive-installer-public/.github/workflows/publish-npm.yml`
- Full maintainer runbook: `docs/LIFEDRIVE_NPM_INSTALLER_RELEASE.md`

The private repository is authoritative. The public repository must contain only the allowlisted installer files and generated release assets. Never copy private keys, certificates, passports, passwords, SIDs, node configuration, host keys, publisher keys, node-specific application MIDs, AV1 records, or private source documentation into the public repository or release bundle.

## Release version rules

LifeDrive releases use semantic versions and annotated source tags:

```text
server version: 0.7.7
source tag:     lifedrive-v0.7.7
npm version:    0.7.7
```

Before choosing a version:

1. Read `apps/lifedrive-server/common.go` for the current `serverVersion`.
2. Read `apps/inoku-web-demo/public/lifedrive-release.json` for the displayed official version.
3. Check `npm view @inoku/lepan version`. The package was renamed from `@inoku/lifedrive` after 0.7.57, and the version series continues across the rename: take the next source-tag patch version, not the (placeholder) version npm shows for the new name. See the rename section of `docs/LIFEDRIVE_NPM_INSTALLER_RELEASE.md`.
4. List existing `lifedrive-v*` Git tags.
5. Choose a version that does not already exist on npm or as a source tag. Normally increment the patch version.

npm versions are immutable. Never reuse or overwrite a published version. If a published package is wrong, fix the source and publish a new patch version.

The template at `apps/lifedrive-installer-public/package.json` must remain `0.0.0-development`. The release workflow or manual release copy sets the actual public version.

## Normal deployment procedure

### 1. Inspect the exact release scope

Run read-only checks before modifying release metadata:

```bash
git status --short
git branch --show-current
git remote -v
git log -5 --oneline --decorate
git diff --check
git diff --stat
```

Release only intentional changes. Include new files required by the feature. Do not assume untracked files are disposable, and do not clean or reset the worktree.

The normal release branch is `main`, and `origin/main` must receive the release commit before the tag is pushed.

### 2. Update both official version locations

Set the same new version in:

- `serverVersion` in `apps/lifedrive-server/common.go`
- `version` in `apps/inoku-web-demo/public/lifedrive-release.json`

Update `releasedAt` in the manifest when the calendar date has changed. Keep the upgrade command:

```text
npx --yes @inoku/lepan@latest --upgrade
```

### 3. Perform static release validation

Do not run tests unless the user explicitly requested them. For a normal release, perform these static validations:

```bash
cd apps/lifedrive-server
LIFEDRIVE_GOCACHE=/private/tmp/lifedrive-release-go-cache
GOCACHE="$LIFEDRIVE_GOCACHE" go build ./...

cd ../inoku-web-demo
npm run build:vue

cd ../..
git diff --check
```

The Go build may print a macOS `IOMasterPort` deprecation warning from `gopsutil`; this is not a LifeDrive compile failure when the command exits successfully.

LifeDrive runs in Leither's `ixgo` interpreter, whose standard-library import
set is smaller than ordinary Go. Do not add `regexp` or `unicode/utf8`; use
simple byte validation and native `for range` character counting instead. A
normal Go build cannot detect an unavailable interpreter package. When backend
imports change, use `minipc` as the staging node until the user says otherwise.
Publish the candidate there and confirm the explicitly published version and
domain render without an import error before tagging the release. Leither
activates published updates automatically; allow its cache to refresh instead
of treating a service restart as a normal upgrade requirement.

Do not restart Leither from the LifeDrive installer. Leither can host other
applications, and the displayed LifeDrive version is local published metadata,
not a reason to restart the node. Read the installed version from the app's
`lifedrive-release.json`; use npm's public `latest` metadata only for the
available-update comparison.

The release workflow installs locked web dependencies with `npm ci` and builds `build:vue`. Do not use the hosted-demo build as a substitute for the LifeDrive web bundle.

### 4. Commit and push the source

Stage only intended release files, verify the staged diff, commit, and push `main`:

```bash
git add <explicit intended paths>
git diff --cached --check
git diff --cached --stat
git commit -m "<release change summary>"
git push origin main
```

After the push, confirm `HEAD` and `origin/main` identify the release commit.

### 5. Create and push the annotated release tag

For version `0.7.7`:

```bash
git tag -a lifedrive-v0.7.7 -m "LifeDrive 0.7.7"
git push origin lifedrive-v0.7.7
```

Pushing the tag starts `.github/workflows/lifedrive-release.yml`. Do not claim deployment is complete merely because the tag exists.

### 6. Monitor the private workflow

Find and follow the run matching the new tag:

```bash
gh run list \
  --repo cfa532/LifeAlbum \
  --workflow lifedrive-release.yml \
  --limit 5

gh run watch <run-id> \
  --repo cfa532/LifeAlbum \
  --exit-status
```

The workflow must:

1. Install web dependencies.
2. Build the LifeDrive Vue app.
3. Assemble the `lifeDrive` archive.
4. Build the Windows and macOS setup packages.
5. Verify that the shared application's manifest, running backend and web
   bundle match the staged release on both `drive.lepan.org` (AV1) and gen8
   before public distribution. If AV1 lags, sync it; see the runbook's
   activation-gate section.
6. Synchronize `cfa532/lifedrive-installer`.
7. Create the public GitHub release and upload all six assets.

The staged installer input is a private draft-release asset. Activate its
audited `lifeDrive/` payload on the retained publisher before this gate can
pass; then rerun the failed release job. Do not publish npm first to obtain a
bundle for activation. The public npm workflow independently enforces this
gate because npm `latest` drives the web app's upgrade notice. See the release
runbook for the private-staging commands. A household installer only
synchronizes, including on a node that holds publishing authority.

The required public assets are:

```text
lifedrive-install.sh
lifedrive-bundle.tar.gz
lifedrive-bundle.tar.gz.sha256
LePan-Setup-windows-x64.exe
LePan-Setup-macos-arm64.pkg
LePan-Setup-macos-x64.pkg
```

### 7. Monitor trusted npm publishing

Publishing the public GitHub release triggers the public repository's `publish-npm.yml` workflow through npm trusted publishing:

```bash
gh run list \
  --repo cfa532/lifedrive-installer \
  --workflow publish-npm.yml \
  --limit 5
```

Wait until the run for the new release reports `success`.

### 8. Verify the completed release

Deployment is complete only after all of these checks succeed:

```bash
npm view @inoku/lepan@<version> version dist.integrity dist-tags.latest

gh release view lifedrive-v<version> \
  --repo cfa532/lifedrive-installer

git status --short
git log -1 --oneline --decorate
git ls-remote --tags origin refs/tags/lifedrive-v<version>
```

Confirm:

- npm returns the new immutable version.
- `dist-tags.latest` points to that version for a normal production release.
- npm returns a non-empty integrity value.
- The public GitHub release is neither a draft nor a prerelease.
- The public release has exactly the expected shell bootstrap, archive, checksum, Windows executable, and two macOS packages.
- The source release commit and annotated tag are present remotely.
- The private source working tree is clean after the release.

Give the user a pinned command so they receive the verified build even if `latest` later changes:

```bash
npx --yes @inoku/lepan@<version> --upgrade
```

The command must run on the server where Leither is running.

## Manual recovery when private synchronization fails

The private workflow currently requires the `LifeAlbum` Actions secret `LIFEDRIVE_RELEASE_TOKEN`. If the “Synchronize the public installer repository” step fails, inspect the failed log before doing anything else:

```bash
gh run view <run-id> \
  --repo cfa532/LifeAlbum \
  --log-failed
```

If the log shows an empty `GH_TOKEN`, the source build and archive assembly may still be valid, but nothing reached the public repository. Prefer repairing `LIFEDRIVE_RELEASE_TOKEN` and rerunning the workflow. When the user needs the release immediately, use the following manual recovery without changing or recreating the already-pushed source tag.

### 1. Establish the exact tagged source

Confirm the current clean checkout is the intended tag and record the full source commit:

```bash
git status --short
git rev-parse HEAD
git tag --points-at HEAD
```

Do not assemble a public release from uncommitted source or a different commit than the source tag.

### 2. Build the LifeDrive web bundle

```bash
npm --prefix apps/inoku-web-demo run build:vue
```

### 3. Create a temporary release workspace

Use a narrowly named temporary directory, never the repository root or a home directory:

```bash
mktemp -d /private/tmp/lifedrive-release-<version>.XXXXXX
```

Record the returned path as `LIFEDRIVE_RELEASE_WORK`. Create this payload:

```text
<release-work>/release/lifeDrive/
```

Copy only:

- `apps/lifedrive-server/README.md`
- `apps/lifedrive-server/*.go`
- `apps/lifedrive-server/*.sh`, **except `lifeDrive.sh`**
- the contents of `apps/inoku-web-demo/dist/lifedrive-web/`

Everything under `lifeDrive/` is the code that gets published, so the script that
does the publishing must not be in it. `lifeDrive.sh` is operator tooling for the
one node holding the publishing key, and belongs in that node's Leither root
beside the application directory, exactly as `tweet1.sh` sits beside `tweet1/`.

Make the copied shell scripts executable. Build the archive from the directory containing `lifeDrive`:

```bash
COPYFILE_DISABLE=1 tar --no-xattrs \
  -C <release-work>/release \
  -czf <release-work>/lifedrive-bundle.tar.gz \
  lifeDrive
```

On macOS, `COPYFILE_DISABLE=1` and `--no-xattrs` are mandatory so Apple metadata is not shipped to Linux nodes.

Create a checksum file whose recorded path is only the archive basename:

```text
<sha256>  lifedrive-bundle.tar.gz
```

Do not record an absolute local path in the checksum file. Verify it from the temporary directory:

```bash
cd <release-work>
shasum -a 256 -c lifedrive-bundle.tar.gz.sha256
tar -tzf lifedrive-bundle.tar.gz
```

The archive listing must contain at least:

```text
lifeDrive/index.html
lifeDrive/lifedrive.js
lifeDrive/lifeDrive-setup.sh
lifeDrive/profile_entries.go
```

It must not contain `lifeDrive/inoku/`. That directory belongs to the hosted
demo; Leither V0.24.05 rejects its duplicated MiMei short names during an app
upgrade.

Also inspect the complete listing for accidental credentials, keys, node configuration, or unrelated source.

### 4. Update only the allowlisted public repository files

Clone the public repository inside the temporary workspace:

```bash
gh repo clone cfa532/lifedrive-installer \
  <release-work>/public-installer
```

Copy only this allowlist:

```text
LifeAlbum/apps/lifedrive-server/PUBLIC_RELEASE_README.md
  -> public-installer/README.md

LifeAlbum/apps/lifedrive-installer-public/package.json
  -> public-installer/package.json

LifeAlbum/apps/lifedrive-installer-public/bin/lifedrive.js
  -> public-installer/bin/lifedrive.js

LifeAlbum/apps/lifedrive-server/lifedrive-install.sh
  -> public-installer/dist/lifedrive-install.sh

<release-work>/lifedrive-bundle.tar.gz
  -> public-installer/dist/lifedrive-bundle.tar.gz

<release-work>/lifedrive-bundle.tar.gz.sha256
  -> public-installer/dist/lifedrive-bundle.tar.gz.sha256

LifeAlbum/apps/lifedrive-installer-public/.github/workflows/publish-npm.yml
  -> public-installer/.github/workflows/publish-npm.yml
```

Set the public package version without creating a Git tag in the public checkout:

```bash
cd <release-work>/public-installer
npm version <version> --no-git-tag-version --allow-same-version
git diff --check
git status --short
git diff --stat
```

Verify the bundle checksum again from `public-installer/dist` before committing.

### 5. Commit and push the public installer

```bash
git add README.md package.json bin/lifedrive.js dist \
  .github/workflows/publish-npm.yml
git diff --cached --check
git commit -m "Prepare lifedrive-v<version> installer"
git push origin main
```

### 6. Create the public release and upload assets

Build the Windows executable and both macOS packages from the same versioned installer input using the packaging scripts under `apps/lifedrive-installer-public/packaging`, or recover them from the matching successful workflow jobs. Create the public release using the same version and include the private source commit in the release notes:

```bash
gh release create lifedrive-v<version> \
  --repo cfa532/lifedrive-installer \
  --title lifedrive-v<version> \
  --notes "LifeDrive installer assets built from private source revision <full-source-sha>." \
  <path-to>/lifedrive-install.sh \
  <release-work>/lifedrive-bundle.tar.gz \
  <release-work>/lifedrive-bundle.tar.gz.sha256 \
  <release-work>/LePan-Setup-windows-x64.exe \
  <release-work>/LePan-Setup-macos-arm64.pkg \
  <release-work>/LePan-Setup-macos-x64.pkg
```

Creating the public release triggers trusted npm publication. If the public release already exists, upload the assets with `gh release upload --clobber`, then manually dispatch `publish-npm.yml` with the intended version instead of trying to create the same release twice.

### 7. Verify npm and the public release

Perform every verification from the normal procedure. A manual public-repository push alone is not a completed deployment; npm and the public release assets must both be verified.

## Failure and safety rules

- Never reuse an npm version.
- Never move or replace a published source tag to point at different code.
- Never claim success after only pushing `main`, pushing a tag, building an archive, or updating the public repository.
- Never manually publish npm from the developer machine. Keep publication in the public repository's OIDC trusted-publishing workflow.
- Never put secrets in a command, release note, workflow log, source file, archive, or public repository.
- Never use a user-supplied key path or copy a publisher key into a bundle.
- Never use destructive Git cleanup to make a release tree clean. Resolve the intended file set explicitly.
- Never publish an archive whose checksum fails or whose contents have not been inspected.
- If `@inoku/lepan@<version>` already exists and is correct, do not republish it.
- If it exists and is incorrect, create a new patch release.
- If application upload reaches Leither `cur` but application backup does not advance `last`, the node upgrade is not deployed; the prior `last` remains active.

## Release handoff format

At completion, tell the user:

1. The published LifeDrive version.
2. Whether npm `latest` points to it.
3. The exact pinned upgrade command.
4. The public GitHub release link.
5. Any remaining operational limitation, especially an automated workflow secret that still needs repair.

Keep the handoff concise, but do not omit a real failure or imply that a partial release succeeded.

## After the release: nodes, direct APK and store submissions

The procedure for upgrading minipc and gen8, publishing the direct Android APK, and
submitting to Google Play and the Apple App Store is in
`docs/LEPAN_AFTER_RELEASE_RUNBOOK.md`; what was actually submitted, with IDs, is in
`docs/LEPAN_STORE_RELEASE_2026-10-01.md`. Rules that hold for all of it:

- Submitting to a store, cancelling a store submission, and publishing the direct APK are
  public actions: do them only when the user asks, and show new release notes first.
- Legal declarations to a store (Apple's export-compliance answer) are the user's to give.
  Describe what the code does and ask; do not choose.
- Never type, store or print a signing passphrase, a store or npm sign-in, or a one-time
  code. The user signs bundles in their own terminal and signs in to the store consoles.
- An upgrade can print a device's private key. Send node-upgrade output to a private file,
  filter it, and shred it.
- Do not commit or push unless asked.
