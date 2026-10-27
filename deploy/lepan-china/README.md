# LePan Shanghai mirror

- Chinese default: https://lepan.org.cn/
- English fallback and language switch: https://lepan.org.cn/en/
- Host: `a1-shanghai`, Aliyun Shanghai, `47.103.106.167`.
- Access: use the existing `al-sh.pem` SSH identity in the sibling
  `china-amnezia` project, as documented by that project's infrastructure record.
  Never copy the key into this directory or the public website.

`python3 deploy/lepan-china/build.py` produces the ignored `dist/` directory.
Only the ten public HTML pages, CSS, and application icon belong in the
published payload. Chinese help, privacy and data-deletion pages are full source pages beside the builder (`support.zh.html`, `privacy.zh.html`, `delete-data.zh.html`);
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

**Public access blocked by Aliyun:** external HTTP requests now return HTTP 403
from `Server: Beaver` with the explicit page title `Non-compliance ICP Filing`.
External HTTPS using `lepan.org.cn` resets the connection. This was independently
observed locally and from the existing Tokyo host. Nginx serves the same hostname
successfully via loopback with a valid certificate; the blocker is upstream of
Nginx. The account/domain owner must resolve the ICP filing/access requirement
with Aliyun before the mirror can be considered publicly available. Do not
report this deployment as publicly verified until that restriction is cleared.

### ICP application status

On 2026-10-23, the owner confirmed that the ICP application has been filed and
estimated approval in about two weeks (around 2026-11-06). This is an estimate,
not confirmation of approval. The website and verified installer mirror remain
installed while approval is pending. After Aliyun clears the restriction, verify
public HTTPS pages and direct installer downloads before declaring public access
restored.
