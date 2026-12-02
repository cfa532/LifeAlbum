# LePan Shanghai mirror

- Chinese default: https://lepan.org.cn/
- English fallback and language switch: https://lepan.org.cn/en/
- Mainland web client (HTTP only): http://drive.lepan.org.cn/ — proxied to this server's Leither.
- Host: `a1-shanghai`, Aliyun Shanghai, `47.103.106.167`.
- Access: use the existing `al-sh.pem` SSH identity in the sibling
  `china-amnezia` project, as documented by that project's infrastructure record.
  Never copy the key into this directory or the public website.

## Leither node (2026-10-30)

`a1-shanghai` now runs the published LePan application as a provider node, the
mainland counterpart of gen8's role:

- Node root: `/home/admin/.local/share/leither` (service account `admin`,
  installed through `apps/lifedrive-server/lifedrive-install.sh`).
- Service: `lifedrive-leither.service` (systemd, enabled, `Leither run`,
  Leither V0.24.71, port **4803**, storage quota 10 GB). The port was moved
  from the installer default 4800 to 4803 because that is the port opened on
  the Aliyun security group; the pre-change file is kept as
  `SystemVars.json.port4800.bak`. Future installer runs read the port from
  `SystemVars.json`.
- Node id `J5_32SvkCibwv4q7mdQJPs8DOaJ`; application
  `FKI2uZtAp6ZjUeecxQ4PvBq4bvK` synced and provided (`mimei sync` + `provide`),
  serving manifest 0.7.85.
- `temp.html` and `service/{dns,mimei}.lua` plus `service/RequestService/` were
  copied from gen8 (`/mnt/2T3/demo`; checksums match minipc). Without
  `temp.html` a bound domain root answers `no template`; Leither must be
  restarted once after the file appears. Install-log note: the private
  installation log is `/home/admin/.lepan-install-private.log` (admin-only).
- Domain bound on the node: `mimei setdomain --mid FKI2… drive.lepan.org.cn`.
  `/etc/hosts` on the server carries a `127.0.0.1 drive.lepan.org.cn` bootstrap
  entry used for the bind verification; the public DNS record was still pending.
- nginx: `sites-available/lepan-drive` proxies `drive.lepan.org.cn` (HTTP only,
  Host passed through, WebSocket upgrade headers) to `127.0.0.1:4803`, and
  rejects TLS on that name so browsers stay on the plain-HTTP origin the client
  requires (same design as AV1's `drive.lepan.org`).
- Host firewall: TCP 4803 accepted and persisted (`netfilter-persistent`);
  the temporary 4800 rule was removed. Externally verified:
  `http://47.103.106.167:4803/getvar?name=ver` answers through the Aliyun
  security group.
- Installer fix pending release: the generated systemd unit quoted
  `WorkingDirectory=`, which systemd 255 rejects as a non-absolute path; the
  source now emits it unquoted and rejects whitespace in service paths.

Pending external steps: none. The public wildcard DNS `*.lepan.org.cn ->
47.103.106.167` is live, and the Aliyun security group allows inbound TCP 4803.
`http://drive.lepan.org.cn/` serves the Leither boot page publicly, and the
current iOS and Android clients fetch it as an entry page alongside
`drive.lepan.org`. The server's `/etc/hosts` entry is kept so the name also
resolves locally.

`python3 deploy/lepan-china/build.py` produces the ignored `dist/` directory.
Only the ten public HTML pages, CSS, and application icon belong in the
published payload. Chinese pages come from `apps/lepan-site/i18n/zh-hans/`, shared with lepan.org;
English pages come from `apps/lepan-site`. Chinese and English download choosers live at `/download/` and `/en/download/`.
Their download links serve files directly from Shanghai, without a GitHub redirect.

The main address always serves Simplified Chinese, regardless of browser language.
Every page links to its English counterpart and back. English is also the source
language for future content that has not yet been translated. No JavaScript,
external fonts, or external image services are required to display this mirror.

## Deployment

Upload the contents of `dist/` to a fresh directory under
`/var/www/lepan.org.cn/releases/` on Shanghai. Switch
`/var/www/lepan.org.cn/current` to that release. Keep earlier directories for
rollback. Install `nginx.conf` at `/etc/nginx/sites-available/lepan.org.cn` and
symlink it into `sites-enabled`; validate with `nginx -t` before reloading.
The configuration requires the certificate below to exist first; initial
issuance used an HTTP-only virtual host with the same ACME challenge webroot.

HTTPS uses the Let's Encrypt certificate at
`/etc/letsencrypt/live/lepan.org.cn/`. Certbot's timer renews it using the
`/var/www/lepan.org.cn/acme` webroot. The deploy hook at
`/etc/letsencrypt/renewal-hooks/deploy/lepan-nginx.sh` validates and reloads Nginx.
HTTP redirects to HTTPS except for certificate validation requests.

The existing host firewall now allows TCP 80 and 443; persistent rules were saved.
Existing VPN and server-agent services remain active. Other Nginx virtual hosts
were preserved.

## Deployment record

2026-12-02: published release `20261202-085853-site`, built from the working tree
that became the commit after 8c0eb09, matching lepan.org Worker version
`39ab3b5f`. The GitHub topic now links the public source repository
cfa532/LifeAlbum and only says that the source code is there. All 21 files'
SHA-256 matched the build. Verified live on the Chinese and English support
pages, homepages, privacy, data deletion and the download choosers. Nginx
validation passed. Previous release `20261202-002440-site` kept for rollback.
Committed and pushed to main after the deploys.

2026-12-02: published release `20261202-002440-site`, built from the working tree
that became the commit after 8c0eb09, matching lepan.org Worker version
`ab35e16f`. The support page (Chinese and English) gains a GitHub topic in
"需要时再深入了解" / "Learn more as you need it", linking the public
cfa532/lifedrive-installer repository. All 21 files' SHA-256 matched the build.
`build.py` no longer copies `.DS_Store` and `deploy/deploy-sites.sh` excludes it
from the upload, so this release carries none; six earlier releases on the
server still contain one. Verified live on the Chinese and English support
pages, homepages, privacy, data deletion and the download choosers, with CSS and
the ICP footer. Nginx validation passed. Previous release
`20261117-115052-ports` kept for rollback. Committed and pushed to main after
the deploys.

2026-11-11: published release `20261111-142626-leither-port` from 6d38359:
step 5 and the homepage say to forward the port "to the port of Leither
service". Checksums matched; verified live on the Chinese and English
homepages and support pages, privacy, the download chooser and the ICP footer.
Previous release `20261111-134250-forwarding` kept for rollback.

2026-11-11: published release `20261111-134250-forwarding`, built from source
commit `80a58d1`, matching lepan.org Worker version `a7781d29`. Support gains the
optional step 5 for port forwarding (home-only is fine and safer; open the
Leither port on the router and forward it to the LePan server; port shown in
设置 → 存储 → Leither 端口), Update LePan becomes its own topic, the firewall
check moves to Troubleshooting, topics are reordered, and the homepage bullet
matches. Upload excluded `.DS_Store`; every file's SHA-256 matched the build.
Verified live: Chinese and English homepages and support pages, privacy, the
download chooser, and the ICP footer. Previous release `20261110-222217-entity`
kept for rollback.

2026-11-10: published release `20261110-222217-entity`. Added the application
operator/developer statement (应用运营方及应用研发方：方超（个人开发者）) to the
privacy policy in all four site languages, required by the 应用宝 review
(problem 2). Verified live on https://lepan.org.cn/privacy; ICP footer intact.

2026-11-10: created the tester invitation on this node's LifeDrive household.
`lifeDrive-owner.sh` (current repo copy; the deployed 0.7.85 copy has stale
`/home/pi/demo` defaults — pass `LIFEDRIVE_WORKDIR=/home/admin/.local/share/leither`)
ran with `LIFEDRIVE_ADD_DEVICE=1 LIFEDRIVE_OWNER_NAME=shanghai
LIFEDRIVE_DEVICE_LABEL=Tester` and registered device `GDHUeZ5PIMO8tTy0WLiJW7Yi2Al`
on drive `5Ua9PcpQRh-HXBTW9zOs87BMNIh`. The invitation file
`lifeDrive-tester-20261110T143421Z.identity.json` (`lifedrive-device-identity`,
imported through the mobile app's pairing import) was copied to the operator's
Desktop as `lepan-tester-20261110.identity.json` for handing to testers and
store reviewers. The household was initialized 2026-10-30 (owner name
`shanghai`, primary-browser identity beside the workdir).

2026-10-30: published release `20261030-153955-footer`. Removed the
author/contact footer line (name and email) from every Mainland page, as
requested for this mirror; `build.py` now strips the line that overseas pages
keep without the email. Verified externally on all four entry pages: no footer
email, no author line, ICP number still present, privacy and deletion-request
contact addresses in page bodies unchanged. No source commit or push made.

2026-10-30: published release `20261030-153245-icp`. `build.py` now injects the
approved ICP number, linked to the MIIT registry, into every page footer. The
upload was checksum-verified against the build; only the footer line differs
from the previous release `20261027-212257-site`. Verified externally: Chinese
and English homepages, the English download chooser, HTTP-to-HTTPS redirection,
and the mirrored `release.json`. Aliyun's filing block cleared with the ICP
approval. No source commit or push made.

2026-10-23: published release `20261023-zh`. Verified public HTTPS Chinese and
English homepages against the generated files, and checked Chinese help, privacy,
data deletion, CSS, icon, and HTTP-to-HTTPS redirection. Nginx configuration
validation passed; no application tests were run. No source commit or push made.

## Installer mirror

`sync-installers.py` downloads the three Windows and macOS installers from the latest public
production GitHub release and verifies every file's size and GitHub SHA-256 digest. Only a completely
verified release is activated by switching `downloads/current` atomically.
Version directories are immutable; a mismatching existing version is rejected.
This script is operator tooling and is never included in the public web root.

Installed tool: `/usr/local/sbin/lepan-sync-installers.py`.
Storage: `/var/www/lepan.org.cn/downloads/lifedrive-v<VERSION>`.
Nginx exposes only the three named installers, `SHA256SUMS`, and `release.json`
under `/download/`; directory listing and staging directories are not exposed.
Resume/range requests are supported by Nginx. Stable URLs have a five-minute cache
lifetime, and the chooser describes the mirrored release without promising that
it automatically follows npm or GitHub latest.

For a future release, run the tool manually on Shanghai. If direct GitHub access
is unavailable, obtain metadata with `gh release view ... --json tagName,assets,url`,
transfer the public JSON, and use `--metadata <JSON> --download-base
https://lepan.org/download`. The alternate origin remains subject to all official
size and digest checks. A changed upstream release causes verification to fail
rather than publishing mismatched files. No recurring sync job has been installed.

The installers are unchanged official packages. Their installation flow may still
contact external services; mirroring these downloads does not rewrite the embedded
installer behavior or make installation fully offline.

2026-10-23 download deployment: mirrored official `lifedrive-v0.7.83` Windows x64,
macOS arm64, and macOS x64 installers. All three files matched GitHub's asset
SHA-256 digests and sizes; `sha256sum -c SHA256SUMS` passed on Shanghai. Activated
site release `20261023-downloads`, with Chinese and English local download pages.
Nginx configuration validation passed and VPN services remained active.

**Public access blocked by Aliyun (resolved 2026-10-30):** external requests had
returned HTTP 403 from `Server: Beaver` with the page title `Non-compliance ICP
Filing`, and external HTTPS reset the connection. After the ICP approval, the
block cleared: external HTTPS serves normally and HTTP redirects to HTTPS.

### ICP application status

Approved 2026-10-30: **京ICP备2026073601号-1**. `build.py` injects this number,
linked to `https://beian.miit.gov.cn/`, into the footer of every generated page
(Chinese, English, and both download choosers); the shared lepan.org source
pages stay free of any filing number. The public-security (公安联网) filing is
complete; its number is not yet displayed and should be added to the same footer
line when available. The 403 filing block cleared with the approval; public
HTTPS pages and direct installer downloads were verified on 2026-10-30.
