# LifeDrive npm Installer Build and Release Runbook

**Audience:** LifeDrive maintainers and release operators

**Package:** `@inoku/lepan`

**Private source repository:** `cfa532/LifeAlbum`

**Public installer repository:** `cfa532/lifedrive-installer`

### Household feature branch packaging

The household feature adds a separate `identity/` directory to the release archive. Build `apps/lifedrive-identity` with `CGO_ENABLED=0` for Linux/macOS on arm64/amd64 and Windows on amd64. Name the Unix outputs `lifedrive-identity-<os>-<arch>` and the Windows output `lifedrive-identity-windows-amd64.exe`. Copy only those five binaries plus `install.sh`, `setup-node.sh`, `setup-node.ps1`, `setup-photo-https.sh`, `setup-photo-https.ps1`, `config.example.json`, and `lifedrive-identity.service` into the archive's `identity/`. Keep it beside `lifeDrive/`, never inside the published application. The normal workflow now assembles both directories; manual recovery must do the same before calculating the checksum.

The npm publishing procedure remains unchanged. Public releases additionally contain one Windows and two architecture-specific macOS setup packages. Never package an actual service configuration, state directory, generated certificate, recovery file, or user authority. Inspect the complete archive and verify checksums as usual. Household mode requires the matching MApp protocol, fixed loopback identity service, and verified native private MiMei access; see [the identity service deployment notes](../apps/lifedrive-identity/README.md). Static builds do not establish the still-outstanding runtime acceptance checks, and this feature must not be promoted as runtime-verified without them.


## The package was renamed to `@inoku/lepan`

Releases up to and including **0.7.57** were published as `@inoku/lifedrive`
(command `lifedrive`). From **0.7.58** the package is `@inoku/lepan` (command
`lepan`). The version series and the `lifedrive-vX.Y.Z` source tags continue
unchanged, and so do the repository `cfa532/lifedrive-installer`, the workflow
`publish-npm.yml` and the file `bin/lifedrive.js` (the command name comes from
`package.json`'s `bin` key, not the file name). Dated release records below still
name the old package because they describe what was true then.

`@inoku/lifedrive` stays at 0.7.57 and is deprecated with a pointer to the new
name. Nodes that already run an older version still upgrade with the new command:

```bash
npx --yes @inoku/lepan@<version> --upgrade
```

**One-time setup before the first `@inoku/lepan` release.** npm trusted publishing
is configured per package and cannot be set up for a name that does not exist, and
this runbook forbids publishing from a developer machine. So the package is
created once by its npm owner, and every real release after that goes through the
workflow:

1. Publish a placeholder, **not** a release version. The workflow skips any version
   that already exists, so a real version published by hand would make the
   release publish nothing.

   ```bash
   npm whoami                       # must be an owner of the @inoku scope
   mkdir /tmp/lepan-stub && cd /tmp/lepan-stub
   cat > package.json <<'JSON'
   {
     "name": "@inoku/lepan",
     "version": "0.0.1",
     "description": "Placeholder. Releases are published by the lifedrive-installer workflow.",
     "license": "UNLICENSED"
   }
   JSON
   npm publish --access public
   ```

   (Write `package.json` directly: `npm init --version=...` does not set the
   version, it prints npm's own.)

2. On npmjs.com, open `@inoku/lepan` > Settings > Trusted Publisher and add GitHub
   Actions with owner `cfa532`, repository `lifedrive-installer`, workflow file
   `publish-npm.yml`, and no environment.
3. Release the next patch version (0.7.58) with the normal procedure below. Confirm
   `npm view @inoku/lepan version dist-tags.latest` shows it as `latest`.
4. Deprecate the old package from the owner's npm login:

   ```bash
   npm deprecate "@inoku/lifedrive@*" "Renamed to @inoku/lepan. Run: npx --yes @inoku/lepan@latest --upgrade"
   ```

## 1. Purpose

This runbook describes how LifeDrive's installation scripts and application bundle become the public npm package used by a Leither-node owner:

```bash
npx --yes @inoku/lepan
```

The npm package carries the launcher, shell installer, application archive, and archive checksum. After npm downloads the package, setup does not need to download a second LifeDrive archive from GitHub. On a fresh host, the installer separately downloads the matching Leither runtime and checksum from the official `vzhan.cn` distribution; no Leither executable, generated node configuration, or keys are added to the npm payload.

The two repositories have different responsibilities:

- `LifeAlbum` is the authoritative private source. It contains the Go MApp, web source, shell scripts, npm-package template, and release workflow.
- `lifedrive-installer` is the public distribution repository. It contains only the public launcher, documentation, built installer assets, and npm publishing workflow.

Do not place a private key, password, SID, host configuration, node-specific App MID, or AV1 registry record in either release bundle.

## 2. Published Package Layout

The release process builds this npm payload:

```text
@inoku/lepan
├── bin/
│   └── lifedrive.js
├── dist/
│   ├── lifedrive-install.sh
│   ├── lifedrive-install.ps1
│   ├── lifedrive-bundle.tar.gz
│   └── lifedrive-bundle.tar.gz.sha256
└── package.json
```

`bin/lifedrive.js` requires Node.js 18 or later. Linux/macOS use `/bin/bash` and
`lifedrive-install.sh`; native x64 Windows uses built-in Windows PowerShell 5.1
and `lifedrive-install.ps1`. The launcher validates the packaged assets and
makes the packaged `dist` directory the LifeDrive release source.

The release workflow also builds `LePan-Setup-windows-x64.exe`,
`LePan-Setup-macos-arm64.pkg`, and `LePan-Setup-macos-x64.pkg`. Each carries the
same versioned npm payload and a private, checksum-verified Node.js 22 runtime.
The runtime remains inside LePan Setup and is not added to the system `PATH`.
The macOS package installs `/Applications/LePan Setup.app` and opens its guided
Terminal setup; the Windows package installs a guided setup launcher and Start
menu entries. Linux and advanced macOS installation continue to use `npx`.

The packaging scripts currently have no release signing credentials. The macOS
application receives an ad-hoc signature, but the `.pkg` is not Developer ID
signed or notarized, and the Windows executable is not Authenticode signed.
Configure signing and notarization with repository secrets before presenting
these packages as a warning-free installation path for non-technical users.
Never commit a certificate or signing password to either repository.

Fresh setup reuses running nodes, or starts a stopped node selected by `--leither-root`, the current directory, `PATH`, or the default `~/.local/share/leither` location. If the target is empty and Leither is missing, it reads the official release index, downloads the OS/architecture binary and SHA-256 sidecar, verifies the checksum, installs without overwriting an existing executable, and initializes private state. It then reports available space on the selected filesystem and saves the user's whole-GB node-wide storage choice; on Linux/macOS it starts the new node to create its key and datastore, writes `Datastore.StorageMax`, then restarts only that newly provisioned managed node and checks readiness; interactive setup defaults to 100 GB, while `--storage-max-gb` or `LIFEDRIVE_STORAGE_MAX_GB` supports unattended setup. Values above current available space are rejected. Existing nodes and upgrades retain their configured limit. The installer then starts Leither through its system service manager. The default local port must be free, the managed process must use the selected executable and working directory, the HTTP version must match the CLI version, and the selected node must appear in process discovery before LifeDrive setup continues. Existing binaries older than V0.24.11 are rejected, not replaced. The official HTTP checksum is a corruption check, not an authenticated signature.

Fresh Linux/macOS installations keep LePan application files in `<Leither root>/lepan` (by default `~/.local/share/leither/lepan`). This also applies to the macOS setup package. The folder contains `lifeDrive/` and `lifedrive-identity/`; compatibility links in the node root preserve the published app identity and service paths. Private node and household state stays in the node root. Existing installations retain their directories during upgrades.

`--no-install-leither`, `--upgrade`, and device-management commands require an already running node and never bootstrap a new one. Nonempty node directories without an executable are preserved for operator recovery. Invalid installer options fail before runtime installation begins.

Leither boot startup is generated locally: `/etc/systemd/system/lifedrive-leither.service` on Linux, `/Library/LaunchDaemons/uk.inoku.leither.plist` on macOS, or the `LifeDrive Leither` SYSTEM Scheduled Task on Windows. Each runs foreground `Leither run` under the selected node directory with crash recovery. Windows also registers `LifeDrive Identity`, opens only the configured Leither port in Windows Firewall, and leaves loopback identity port 4811 closed publicly. macOS registers the selected Leither executable with the Application Firewall and verifies that incoming connections are allowed; **Block all incoming connections** and managed policy can still override the rule. Neither platform installer configures router port forwarding. Configuration and node keys never belong in release assets.

`--leither-service` performs service-only setup and exits before touching LifeDrive application files. It can enable a matching managed service without restarting it. Active processes outside that service are not adopted or killed; operators must arrange a maintenance window and disable any previous boot registration before migration. Different existing service definitions and systemd drop-ins are preserved and rejected for automatic replacement. Ordinary upgrades do not change service definitions or restart Leither. Validate service startup and reboot behavior separately before claiming runtime acceptance.

Publish one cross-platform npm package with `os: ["linux", "darwin", "win32"]` and `cpu: ["x64", "arm64"]`. Darwin supports Intel and Apple Silicon; Windows is explicitly rejected unless the host is x64 because the official distribution currently has only `Leither.windows.amd64`. Keep the template version at `0.0.0-development`. `--help` works without a running Leither process. The archive includes five identity binaries: Linux/macOS AMD64 and ARM64 plus `lifedrive-identity-windows-amd64.exe`, along with `setup-node.ps1` and the cross-platform photo HTTPS helpers. Verify each operating-system deployment separately before describing it as runtime-verified.

The archive expands to one `lifeDrive` directory containing:

- The flat Go MApp source from `apps/lifedrive-server/*.go`.
- The setup and installer shell scripts from `apps/lifedrive-server/*.sh`, excluding publisher-only `lifeDrive.sh`. The retained publisher script stays beside the application directory on the publishing node.
- The server README.
- The built web entry objects: `index.html`, `index.css`, and `lifedrive.js`.

The application archive does not contain user drive data. Installing it replaces application source below the Leither root after saving the previous directory in `deploy-backups`.

## 3. One-Time Release Configuration

### 3.1 Source-repository token

Create a `LifeAlbum` Actions secret named `LIFEDRIVE_RELEASE_TOKEN`. It must authorize the release workflow to perform these operations against `cfa532/lifedrive-installer`:

- Clone and push the public repository, including `.github/workflows/publish-npm.yml`.
- Create a GitHub release.
- Upload or replace the installer release assets.

Use a dedicated, least-privilege GitHub token. For a fine-grained token, grant the public installer repository read/write access to contents and workflows. The source repository's default workflow token cannot write to another repository. The workflow now checks for this secret and verifies authenticated Git push access before building, with a clear failure when the credential is missing or invalid.

Create the token under the `cfa532` account with access to **only**
`lifedrive-installer`, **Contents: Read and write**, and **Workflows: Read and
write** (Metadata read access is automatic). Store its value directly in the
private repository's Actions secret; never put it in a command argument, log,
source file, or release asset. Record its expiration date here after setup and
rotate the secret before it expires. The dedicated `LifeDrive installer release`
token created on September 10, 2026 expires on **September 10, 2027**. Do not reuse
a developer's broad GitHub CLI login credential as the release secret.

The initial credential-only verification passed in [run 34435184333](https://github.com/cfa532/LifeAlbum/actions/runs/34435184333)
on September 10, 2026: API authentication, public clone, and Git push dry run
succeeded, and packaging was skipped.

After setting or rotating the secret, run the credential-only workflow:

```bash
gh workflow run lifedrive-release.yml --repo cfa532/LifeAlbum \
  --ref main -f verify_credentials=true
```

This checks authentication and negotiates an authenticated Git push with
`--dry-run`; it changes no refs or releases and skips all packaging. It does not
exercise workflow-file updates or release-asset uploads. The next new-version
release verifies those operations. `gh auth setup-git` is required on the runner
so Git uses the same dedicated token as GitHub CLI.

For an actual manual release, supply `release_tag`; checkout uses that exact tag
rather than the workflow dispatch branch. Do not rerun an already published
release merely to verify a token, since old workflows can replace its assets.

### 3.2 npm trusted publishing

The npm owner of `@inoku/lepan` must configure a trusted publisher for:

- Organization or user: `cfa532`
- Repository: `lifedrive-installer`
- Workflow: `publish-npm.yml`

On npmjs.com the publisher is added under the package's Settings, Trusted Publisher, GitHub
Actions. Two details caused a failed release: the form must be **saved** (adding it needs the
owner's security key, and a half-finished attempt leaves the section showing the publisher
chooser with nothing configured), and **Allow npm publish** must be ticked. Without it the
workflow's `npm publish` is refused. npm marks the option "not recommended" because it skips
staged publishing, which would need a manual approval per release; an unattended workflow
cannot work without it.

The public workflow requests `id-token: write` and runs `npm publish --access public`. No long-lived npm token belongs in the repository. The npm scope and first package publication must be established by an authorized npm owner before the trusted workflow can publish later versions.

### 3.3 Local release tools

A release operator needs Git, GitHub CLI, Node.js 18 or later, npm, `tar`, and a SHA-256 tool. Authenticate Git and GitHub CLI with accounts authorized for both repositories. Local npm authentication is unnecessary for the normal trusted-publishing path.

## 4. Version Rules

LifeDrive uses semantic versions such as `0.7.5` and source tags such as `lifedrive-v0.7.5`.

Before choosing a version, read `serverVersion`, the official manifest at
`apps/inoku-web-demo/public/lifedrive-release.json`, `npm view @inoku/lepan version`,
and existing `lifedrive-v*` source tags. Continue the tag version series across
the package rename; choose an unused patch version.

Before tagging:

1. Set `serverVersion` and the official manifest's `version` to the same value.
2. Set `releasedAt` to the release date in Asia/Shanghai when the date changes.
   Keep the manifest command `npx --yes @inoku/lepan@latest --upgrade`.
3. Confirm the exact version is absent from npm and local/remote source tags.
4. Perform the static builds below, stage only intended files, inspect the staged
   diff, then commit and push the release to `main`.
5. Confirm `HEAD`, `origin/main`, and remote `main` identify the release commit
   before creating the annotated tag. Record its full SHA.

Work on the current branch. Preserve unrelated changes; never reset or clean the
checkout to make it releasable. If another chat edits the workspace after the tag
is created, validate and deploy the immutable tag's payload, not the current
working files or a concurrently rebuilt `dist` directory. A separate temporary
source snapshot can be created with `git archive <tag> | tar -x -C <snapshot>`;
build that snapshot independently when comparing generated web assets. Do not
switch branches or move an existing release tag.
The template `apps/lifedrive-installer-public/package.json` intentionally contains `0.0.0-development`. The release workflow writes the tag version into the public repository's `package.json`; do not permanently replace the template version for each release.

npm versions are immutable. If a published package is wrong, fix the source and publish a new patch version. Do not reuse a version number or rely on replacing an existing npm tarball.

## 5. Normal Automated Release

Inspect the exact release scope first:

```bash
git status --short
git branch --show-current
git remote -v
git log -5 --oneline --decorate
git diff --check
git diff --stat
```

Do not run tests unless explicitly requested. Perform the required production
compilation and web build; also compile the identity service when it changes:

```bash
(cd apps/lifedrive-server && GOCACHE=/private/tmp/lifedrive-release-go-cache go build ./...)
(cd apps/lifedrive-identity && GOCACHE=/private/tmp/lifedrive-identity-build-cache go build -o /private/tmp/lifedrive-identity-release .)
npm --prefix apps/inoku-web-demo run build:vue
git diff --check
```

The web build must be `build:vue`, not the hosted-demo build. For changed MApp
imports, confirm Leither's smaller interpreter import set supports them and stage
on minipc before tagging; a normal Go compile cannot detect an unavailable
interpreter package. Do not add `regexp` or `unicode/utf8` to the MApp.

Stage explicit intended paths, verify `git diff --cached --check` and
`git diff --cached --stat`, commit, then `git push origin main`.

From the `LifeAlbum` repository, create and push an annotated tag after the release commit is on `main`:

```bash
git tag -a lifedrive-v0.7.5 -m "LifeDrive 0.7.5"
git push origin lifedrive-v0.7.5
```

Replace `0.7.5` with the new version. Pushing the tag starts `.github/workflows/lifedrive-release.yml`, which performs this sequence:

1. Checks out the tagged private source revision.
2. Installs locked web dependencies with `npm ci`.
3. Builds the Vue application with `npm run build:vue`.
4. Builds the five identity binaries (Linux/macOS arm64 and amd64, Windows amd64)
   and stages only the allowlisted identity support files.
5. Copies the Go entries, shell scripts **excluding `lifeDrive.sh`**, server README,
   and built web objects into `release/lifeDrive`.
6. Archives `lifeDrive/` and `identity/` without platform metadata and writes a
   checksum whose filename is only `lifedrive-bundle.tar.gz`.
7. Stages the versioned npm payload as an asset of a **private draft** release.
8. Builds the Windows setup executable and both macOS packages, embedding the
   same versioned payload and verified Node.js runtime.
9. Requires the shared application's manifest, running backend and web bundle
   to match the staged release on both `http://drive.lepan.org` (AV1, the browser
   entry and share-link page) and `http://gen8.leither.uk:8002` (gen8). The job
   stops before public distribution if either does not serve it yet.
10. Synchronizes only allowlisted files to `cfa532/lifedrive-installer` using
   `LIFEDRIVE_RELEASE_TOKEN`.
11. Creates the matching final public release and uploads all six expected assets.
12. The public repository's `publish-npm.yml` independently verifies shared-app
    activation before publishing `@inoku/lepan` using OIDC
    trusted publishing. It skips a version that already exists; that skip does
    not by itself prove the existing package is correct.

The workflow does **not** hold the shared application's publishing identity.
After private staging, activate the audited candidate on minipc using the
[node deployment procedure](LEPAN_AFTER_RELEASE_RUNBOOK.md#12-publish-the-shared-application-on-minipc),
then rerun the failed release job. This activation is a prerequisite for public
installer distribution and npm publication. Household identity upgrades follow
the completed public release.

Retrieve the exact staged payload without publishing npm first:

```bash
gh release download lifedrive-v<version> --repo cfa532/LifeAlbum \
  --pattern installer-input.tar.gz --dir <private-release-work>
tar -xzf <private-release-work>/installer-input.tar.gz -C <private-release-work>
```

Verify `dist/lifedrive-bundle.tar.gz` against its sidecar, inspect the entire
allowlist, and confirm the tagged source version before copying only `lifeDrive/`
to the verified publisher. Preserve newer direct-Android update metadata already
published separately. Require upload, backup, publication, matching local/network
`last`, explicit-version health and public-domain health to succeed. The workflow's
activation gate additionally compares the served web bundle with the staged one.
Use `gh run rerun <run-id> --repo cfa532/LifeAlbum --failed` after activation.

AV1 and gen8 sync the new version from minipc on their own, usually within
minutes. AV1 can lag: for 0.7.102 (2026-12-03) it still had the previous
version an hour after publication. The gate's message names the node that does
not serve the release. Compare `getvar?name=mmversions&arg0=<app>` on that node
with minipc's, and if it lacks the new version, sync it from that node's
Leither directory (`/root/demo` on AV1):

```bash
./Leither mimei sync --mid FKI2uZtAp6ZjUeecxQ4PvBq4bvK
```

Both workflow gates use `bin/lifedrive.js --verify-release <version>` from the
versioned installer input. The public gate also covers manual dispatch, so a
manually created GitHub release cannot advance npm `latest` ahead of activation.
The web upgrade notice shows the npm `latest` version and gives the `@latest`
command, so a command copied from a stale page never installs an older release.

A release is not complete merely because the source tag exists. Both repository
workflows, the actual npm download verification, shared-application publication,
and requested node activation checks must succeed. npm publication alone does
not activate the shared application.

## 6. Release Verification

Inspect the private build-and-synchronize workflow:

```bash
gh run list --repo cfa532/LifeAlbum --workflow lifedrive-release.yml --limit 5
gh run watch <run-id> --repo cfa532/LifeAlbum --exit-status
```

Inspect the public npm workflow:

```bash
gh run list --repo cfa532/lifedrive-installer --workflow publish-npm.yml --limit 5
gh run watch <run-id> --repo cfa532/lifedrive-installer --exit-status
```

Verify the immutable npm version, integrity and production `latest` tag, using
this release's version in place of `<version>`:

```bash
npm view @inoku/lepan@<version> version dist.integrity dist-tags.latest --prefer-online
LIFEDRIVE_NPM_VERIFY="$(mktemp -d /private/tmp/lepan-npm-verify.XXXXXX)"
npm pack @inoku/lepan@<version> --ignore-scripts --prefer-online \
  --cache "$LIFEDRIVE_NPM_VERIFY/cache" --pack-destination "$LIFEDRIVE_NPM_VERIFY" --json
```

A successful metadata lookup is not a successful installation download. Require
`npm pack` to complete from the isolated cache and compare its reported integrity
with `dist.integrity`. Inspect the downloaded package's launcher against the tagged
source, then verify its bundled archive checksum and complete allowlisted file
listing. Do not declare the release ready while the actual tarball returns 404.

Verify the public GitHub release contains all six standalone assets:

```bash
gh release view lifedrive-v0.7.5 --repo cfa532/lifedrive-installer
```

The expected assets are:

```text
lifedrive-install.sh
lifedrive-bundle.tar.gz
lifedrive-bundle.tar.gz.sha256
LePan-Setup-windows-x64.exe
LePan-Setup-macos-arm64.pkg
LePan-Setup-macos-x64.pkg
```

The shared application must already be active before npm publication, as
enforced by both workflow gates. npm publication distributes installer files; household upgrades
only synchronize the existing shared App MID and cannot publish its new code.
Follow the publishing-node procedure in
[the after-release runbook](LEPAN_AFTER_RELEASE_RUNBOOK.md#1-upgrading-nodes)
using the verified immutable release archive, the existing publisher script and
retained identity on minipc. Confirm the backup advances `last`, publication
succeeds, and both the explicitly committed version and served
`:last/lifedrive-release.json` report the new version. Do not restart Leither or
ask household users to supply a publisher key. A successful npm release with an
older published app is not an activated household upgrade.

Then run the exact installer on the requested existing nodes, including minipc
and gen8 when those deployments are in scope:

```bash
npx --yes @inoku/lepan@<version> --upgrade
```

Follow the [node procedure](LEPAN_AFTER_RELEASE_RUNBOOK.md#1-upgrading-nodes):
keep raw output private, require exit zero and the active-version confirmation,
and verify the running identity binary as well as the shared app. Household
upgrades preserve users and device keys, restart only the identity service, and
never restart Leither. The new browser app can arrive automatically while a
node still runs an older identity binary; app synchronization alone does not
install new native operations such as network-drive IPFS imports.

Before handoff, confirm npm `latest` and integrity, all six final public assets,
remote source commit/tag, shared-app explicit/`last` health and manifest, matching
web checksums, and the running identity binary on each upgraded node. Confirm
the source tree is clean or identify unrelated concurrent changes left intact.
Provide the pinned upgrade command, public release URL, nodes actually upgraded,
and any remaining activation or download limitation. Never report an
interrupted upgrade as successful.

Fresh-node setup and additional-device enrollment are separate operations. Keep
identity bundles private; do not issue or revoke a device merely to validate an
existing-node upgrade.

## 7. Manual Recovery When Source Automation Cannot Synchronize

Prefer fixing `LIFEDRIVE_RELEASE_TOKEN` and rerunning the private workflow. Use the following recovery path only when a release must proceed and the tagged source is already correct.

### 7.1 Build the release assets

Export the exact tag into a temporary source snapshot without changing the
current checkout or including uncommitted files. Run from the LifeAlbum checkout;
replace the example version with the intended immutable release:

```bash
LIFEDRIVE_VERSION="0.7.76"
LIFEDRIVE_RELEASE_WORK="$(mktemp -d /private/tmp/lifedrive-release.XXXXXX)"
LIFEDRIVE_SOURCE_ROOT="$LIFEDRIVE_RELEASE_WORK/source"
mkdir -p "$LIFEDRIVE_SOURCE_ROOT"
git archive "lifedrive-v$LIFEDRIVE_VERSION" | tar -x -C "$LIFEDRIVE_SOURCE_ROOT"
cd "$LIFEDRIVE_SOURCE_ROOT"
npm --prefix apps/inoku-web-demo ci
npm --prefix apps/inoku-web-demo run build:vue
```

From this tagged snapshot, assemble the same payload as the workflow, using the
same `LIFEDRIVE_RELEASE_WORK` and `LIFEDRIVE_SOURCE_ROOT` values:

```bash

mkdir -p "$LIFEDRIVE_RELEASE_WORK/release/lifeDrive"
mkdir -p "$LIFEDRIVE_RELEASE_WORK/release/identity"
cp apps/lifedrive-server/README.md "$LIFEDRIVE_RELEASE_WORK/release/lifeDrive/"
cp apps/lifedrive-server/*.go "$LIFEDRIVE_RELEASE_WORK/release/lifeDrive/"
cp apps/lifedrive-server/*.sh "$LIFEDRIVE_RELEASE_WORK/release/lifeDrive/"
rm -f "$LIFEDRIVE_RELEASE_WORK/release/lifeDrive/lifeDrive.sh"
cp -R apps/inoku-web-demo/dist/lifedrive-web/. "$LIFEDRIVE_RELEASE_WORK/release/lifeDrive/"
chmod 700 "$LIFEDRIVE_RELEASE_WORK"/release/lifeDrive/*.sh

for os in linux darwin; do
  for arch in amd64 arm64; do
    (cd apps/lifedrive-identity && CGO_ENABLED=0 GOOS="$os" GOARCH="$arch" \
      go build -trimpath -o "$LIFEDRIVE_RELEASE_WORK/release/identity/lifedrive-identity-$os-$arch" .)
  done
done
(cd apps/lifedrive-identity && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 \
  go build -trimpath -o "$LIFEDRIVE_RELEASE_WORK/release/identity/lifedrive-identity-windows-amd64.exe" .)
cp apps/lifedrive-identity/{install.sh,setup-node.sh,setup-node.ps1,setup-photo-https.sh,setup-photo-https.ps1,config.example.json,lifedrive-identity.service} \
  "$LIFEDRIVE_RELEASE_WORK/release/identity/"

cd "$LIFEDRIVE_RELEASE_WORK/release"
COPYFILE_DISABLE=1 tar --no-xattrs -czf ../lifedrive-bundle.tar.gz lifeDrive identity
cd "$LIFEDRIVE_RELEASE_WORK"
shasum -a 256 lifedrive-bundle.tar.gz > lifedrive-bundle.tar.gz.sha256
```

`LIFEDRIVE_SOURCE_ROOT` records the immutable tagged snapshot location for the public-repository copy step below. On Linux, use `sha256sum lifedrive-bundle.tar.gz > lifedrive-bundle.tar.gz.sha256` when `shasum` is unavailable.

Before distribution, verify both the checksum and archive contents:

```bash
shasum -a 256 -c lifedrive-bundle.tar.gz.sha256
tar -tzf lifedrive-bundle.tar.gz
```

Linux may use `sha256sum -c` instead of `shasum -a 256 -c`. The archive must contain `lifeDrive/lifeDrive-setup.sh`, the Go entries, built web objects, `identity/setup-node.ps1`, and all five identity binaries. A macOS build must set `COPYFILE_DISABLE=1` and use `tar --no-xattrs` so Apple metadata does not produce warnings on Linux nodes.

### 7.2 Update the public installer repository

Clone `cfa532/lifedrive-installer` beside the assembled assets:

```bash
gh repo clone cfa532/lifedrive-installer "$LIFEDRIVE_RELEASE_WORK/public-installer"
cd "$LIFEDRIVE_RELEASE_WORK/public-installer"
```

Copy only the allowlisted public files and assembled assets:

```bash
mkdir -p bin dist .github/workflows
cp "$LIFEDRIVE_SOURCE_ROOT/apps/lifedrive-server/PUBLIC_RELEASE_README.md" README.md
cp "$LIFEDRIVE_SOURCE_ROOT/docs/LIFEDRIVE_USER_MANUAL.md" USER_MANUAL.md
cp "$LIFEDRIVE_SOURCE_ROOT/apps/lifedrive-installer-public/package.json" package.json
cp "$LIFEDRIVE_SOURCE_ROOT/apps/lifedrive-installer-public/bin/lifedrive.js" bin/lifedrive.js
cp "$LIFEDRIVE_SOURCE_ROOT/apps/lifedrive-server/lifedrive-install.sh" dist/lifedrive-install.sh
cp "$LIFEDRIVE_SOURCE_ROOT/apps/lifedrive-server/lifedrive-install.ps1" dist/lifedrive-install.ps1
cp "$LIFEDRIVE_RELEASE_WORK/lifedrive-bundle.tar.gz" dist/
cp "$LIFEDRIVE_RELEASE_WORK/lifedrive-bundle.tar.gz.sha256" dist/
cp "$LIFEDRIVE_SOURCE_ROOT/apps/lifedrive-installer-public/.github/workflows/publish-npm.yml" .github/workflows/publish-npm.yml
```

Do not copy a private source file merely because it exists in the checkout—only these allowlisted files belong in the public repository.

Set the public package version, review the diff, commit, and push:

```bash
npm version 0.7.5 --no-git-tag-version --allow-same-version
git diff --check
git add README.md USER_MANUAL.md package.json bin/lifedrive.js dist .github/workflows/publish-npm.yml
git commit -m "Prepare lifedrive-v0.7.5 installer"
git push origin main
```

Run the public npm workflow manually:

```bash
gh workflow run publish-npm.yml \
  --repo cfa532/lifedrive-installer \
  -f version=0.7.5
```

Build the native packages from the same versioned installer input with
`packaging/windows/build.ps1` on Windows and `packaging/macos/build.sh` on
macOS, or recover the matching artifacts from a successful platform job. Create
or update the public GitHub release and upload all six standalone assets if the
private workflow did not do so. Then perform every verification in Section 6.
Manual npm publication from a developer laptop is not the normal fallback;
keep package publication under the public repository's trusted OIDC workflow.

## 8. Failure Diagnosis

### Empty `GH_TOKEN` in the private workflow

Symptom: synchronization fails immediately and the log shows that `GH_TOKEN` is empty.

Action: create or repair the `LifeAlbum` secret `LIFEDRIVE_RELEASE_TOKEN`, then run the credential-only check from Section 3.1. Resume the release only if it has not already been completed through the fallback. Do not rerun an old publishing workflow against an already published version just to check authentication.

### Public repository updated but npm version is missing

Inspect `publish-npm.yml`. Confirm npm trusted-publisher settings match the public repository and workflow filename exactly, and confirm the job received OIDC permission. Rerun the workflow with the intended version after fixing configuration.

### The publish step logged success but `npm view` says the version is missing

The package takes a few minutes to appear on the registry, and the local npm CLI caches a
"not found" result, so repeating `npm view` can stay wrong for much longer. Read the
registry directly, or bypass the cache:

```bash
npm view @inoku/lepan@<version> version dist.integrity dist-tags.latest --prefer-online
curl -s https://registry.npmjs.org/@inoku%2flepan | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['dist-tags'], '<version>' in d['versions'])"
```

The publish job's own log ending in `+ @inoku/lepan@<version>` is the proof that npm accepted
it. Do not republish.

### Metadata exists but the installation tarball returns 404

This occurred with 0.7.66: npm exposed the version before the tarball could be
downloaded. Keep the published version immutable and repeat the isolated-cache
`npm pack` verification above after propagation. Do not republish or report
success based only on `npm view` or the workflow's publish message.

If an immediate fallback is needed, verify the matching public repository tag
and its versioned payload before providing its GitHub tag archive to `npx`.
Keep the same version and requested installer arguments; never substitute an
unverified branch archive. Complete npm download verification afterward.

### Installer says installed files are newer than the published app

New releases prevent this condition in two places: public/npm publication waits
for shared-app activation, and both Unix and Windows upgrades synchronize and
verify the candidate manifest and backend before replacing app files or stopping
the account service. An unavailable candidate leaves the existing installation
intact and asks the user to try again later. Household upgrades only synchronize,
including on a node that holds publishing authority; release publication remains
an explicit maintainer operation.

The npm package is present, but the shared application has not been activated.
Publish the verified release's `lifeDrive/` payload on minipc with the retained
publisher script. Confirm backup advances `last`, publication succeeds, and the
explicit and `last` manifests report the release. Then rerun the **same pinned
version** on the affected household node. Do not create a new npm patch, change
the source tag, restart Leither, delete app versions, or give the household node
a publisher key just to resolve this missing step. This was the 0.7.75 failure.

### A node's npm download stalls after the package was verified elsewhere

Use the [verified offline fallback](LEPAN_AFTER_RELEASE_RUNBOOK.md#14-verified-offline-installer-fallback).
Transfer the exact audited npm tarball, verify its digest again on the target,
and use its matching cached dependencies. Stop only the identified stalled
npm download, after confirming that it has not launched the installer. Never
run two installers concurrently. Keep the pinned version and all intended
installer arguments. A failed online attempt is not a completed upgrade; record
the successful offline attempt and final runtime checks separately. This was
the gen8 fallback for 0.7.76.

### The publish step fails with `404 Not Found - PUT /@inoku%2flepan`

The workflow had a valid GitHub identity (the provenance statement is signed) but npm
refused it: the trusted publisher on the package is missing or does not match. Check
Section 3.2: the form saved, owner `cfa532`, repository `lifedrive-installer`, workflow
file `publish-npm.yml`, no environment, and **Allow npm publish** ticked. A manual dispatch
(`gh workflow run publish-npm.yml --repo cfa532/lifedrive-installer -f version=<version>`)
repeats the publish once that is fixed; no new tag or version is needed.

### npm reports that the version already exists

Compare `npm view` output with the intended release. If the existing package is correct, treat publication as complete. If it is wrong, increment the patch version, create a new source commit and tag, and publish that version.

### Installer checksum fails

Do not publish or run the archive. Rebuild the archive and checksum together from the same source revision. Confirm the checksum file records only the archive basename, not an operator's absolute temporary path.

### Setup uploads application `cur` but does not advance `last`

The application is not deployed. Inspect the Leither node, then rerun publication with the same retained identity. Do not claim success until application backup advances `last`, the expected App MID is returned, and publication succeeds. The previous `last` remains the active web and MApp version.

## 9. Release Record

For each release, retain these facts in the source commit, tag, workflow logs, or release notes:

- Source commit and `lifedrive-v*` tag.
- LifeDrive server version.
- Public installer repository commit.
- npm package version and integrity value.
- Public GitHub release URL.
- Non-production Leither node used for the installer rerun.
- Resulting App MID and active application `last` version, excluding all credentials.

### GitHub Actions artifact storage quota

The release workflow stages its installer input and native setup packages as assets
of a draft release in the private LifeAlbum repository. These allowlisted build
files stay private and avoid the shared Actions artifact-storage quota. The public
release still contains only the six final distribution assets. The draft is kept
for recovery; it must never be published as a public distribution release.

If an older tagged workflow fails at `Upload cross-platform installer input` with
`Artifact storage quota has been hit`, dispatch the current main-branch workflow
with `release_tag` set to the existing immutable source tag. The workflow checks
out that tag for all application and packaging source; do not move the tag.


## Bundled encrypted chat receiver

The private release workflow also builds
`apps/wechat-ingester/cmd/receiver` into the identity payload for Linux and
macOS AMD64/ARM64 and Windows AMD64. The ordinary installers already copy all
identity assets, and the identity service manages this receiver after private
account setup. No additional public release asset or separate node installer
is needed. Preserve the six-asset release contract.

Only this encrypted-only target is allowlisted for distribution; never package
the full Mac ingester, WeChat extraction libraries, keys, private configuration,
or the external key-acquisition helper. The workflow checks capture dependency
exclusion. See `LIFEDRIVE_WECHAT_RECEIVER_INSTALLATION.md` for runtime setup and
migration, and keep Windows runtime validation marked as pending.
