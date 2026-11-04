# WeChat ingester — end-to-end test runbook (gen8)

For user setup, start with [LePan WeChat backup setup and user manual](LEPAN_WECHAT_BACKUP_USER_MANUAL.md). Windows development and testing remain required.

Run this from the local project on the Mac. It deploys the ingester to the gen8
node and backs up one WeChat conversation's chats + images to LePan, then shows
how to view the result on cPhone. Everything is built from source; no prebuilt
binaries required.

gen8 is **linux/amd64**, Leither **V0.24.72**, running in `/mnt/6T2/demo`
(`leither-demo.service`, port 8002). Find the root from the running process
(`readlink -f /proc/$(pgrep -x Leither)/cwd`) rather than trusting a path.

> **Current path for chats: "Encrypted chats for the LePan apps" at the end.**
> Sections 1–7 are the original node-side test: they ship the WeChat database
> keys and decrypted chats to the node and give images public `lepan.org` links.
> Keep them for media experiments only.
>
> As run on gen8 (2026-11): copy the binary to `/mnt/6T2/demo/wci`; run `serve`
> on `127.0.0.1:8787` and reach it from the Mac through
> `ssh -L 18787:127.0.0.1:8787 pi@<gen8>` instead of binding `0.0.0.0` on the LAN;
> keep the token in `~/.wci-token` (mode 600). Tailscale (`pi@100.79.13.15`) is
> the steadiest route to gen8. `sqlite3` is needed on the node only for the
> original node-side path.

---

## 0a. Get the code (branch `wechat-ingester`)

All of `serve` / `push` / `wxgf` / `hydrate` / `-suffix` live on this branch:

```bash
cd ~/Documents/GitHub/LifeAlbum
git fetch origin
git checkout wechat-ingester && git pull --ff-only
git log --oneline -1   # expect: fa0e21d push: add -suffix … (or newer)
```

---

## 0b. Pick the account — WeChat, NOT WeChat2

Two accounts live in the container. **You must choose; the tool won't guess**,
because this decides whose chats get uploaded to the node.

| folder (under `xwechat_files/`) | DBs | conversations | media | last active |
|---|---|---|---|---|
| `wxid_oh2a7t0mcwo12_750b` | 517 MB | 148 | 3.9 GB | 2026‑11‑02 (live) |
| `wxid_a8mlhnuaal1j22_9326` | 48 MB | 17 | 25 MB | 2026‑09‑06 (stale) |

Set these to the account you mean by "WeChat":

```bash
# the folder name under xwechat_files (WITH the _xxxx suffix):
ACCT=wxid_oh2a7t0mcwo12_750b
# the bare wxid (WITHOUT the _xxxx folder suffix) — used for self-message detection:
OWNER=wxid_oh2a7t0mcwo12

BASE=~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/$ACCT
ls "$BASE/db_storage/message"/message_*.db   # sanity: the DBs exist
```

> Swap in the `a8mlhnuaal1j22` values if that is the one you call WeChat.

---

## 1. Build from the local project

```bash
cd ~/Documents/GitHub/LifeAlbum/apps/wechat-ingester

# Mac binary (capture / push side)
go build -o ./wci .

# Package the Mac helper with the same bundle ID and Developer ID each time.
bash scripts/package-macos-wci.sh ./wci './WeChat Backup.app' \
  'Developer ID Application: <your identity>'

# gen8 binary (linux/amd64)
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ./wci-gen8 .
```

For scheduled Mac capture, authorize the installed `wci` in System Settings →
Privacy & Security → Files & Folders → WeChat Backup → WeChat. Install the signed
bundle at `~/Applications/WeChat Backup.app` and use the updated capture wrapper
and launch-agent template. A file-open `operation not
permitted` error is a privacy-access failure, distinct from initial key
acquisition. Routine `chat-push` uses saved keys and does not require attaching
to the WeChat process. Keep SIP enabled when resolving this file permission.
After replacing a previously ad-hoc-signed helper, reopen System Settings and
renew its scoped WeChat permission if necessary; signing never grants it.

---

## 2. Deploy to gen8 + check node dependencies

```bash
scp ./wci-gen8 pi@gen8:~/demo/wci
ssh pi@gen8 'chmod +x ~/demo/wci; \
  echo "deps:"; which sqlite3 ffmpeg || echo "MISSING — run: sudo apt-get install -y sqlite3 ffmpeg"; \
  ~/demo/wci -h | head -2'
```

`sqlite3` is required (the extractor reads decrypted DBs through it). `ffmpeg`
is required only to transcode `wxgf` images to JPEG; without it those fall back
to a thumbnail preview.

---

## 3. Get the image key (for `.dat` / `wxgf` decode)

The per-DB SQLCipher keys are already in `~/.config/wxcli/config.json`. The
image key is separate and per-account:

```bash
wxkey image-key          # for the chosen account; note the .key (16 chars) and .xor_key
```

Record them — you pass them to `push` as `-imageaes <key>` and `-imagexor <xor>`.

---

## 4. Start the ingest endpoint on gen8

For a LAN test, bind to the LAN so the Mac can reach it. Pick a token and keep it.

```bash
ssh pi@gen8
export WCI_TOKEN=$(openssl rand -hex 16); echo "TOKEN=$WCI_TOKEN"   # copy this
mkdir -p ~/wechat-archive ~/wci-tmp
~/demo/wci serve -addr 0.0.0.0:8787 -token "$WCI_TOKEN" \
  -archive ~/wechat-archive -leither /home/pi/demo/Leither \
  -tmp ~/wci-tmp -ffmpeg ffmpeg
# leave this running; it prints one line and waits for /ingest
```

From the Mac, confirm it is reachable:

```bash
curl -s http://gen8:8787/healthz    # -> {"ok":true}
```

> Security: plain HTTP over the LAN exposes the token and data on the LAN — fine
> for a home test. For off-site use, run `serve` on `127.0.0.1:8787` behind a
> Cloudflare Tunnel instead (see `LIFEDRIVE_WECHAT_INGESTER.md` §4a) and push to
> `https://wci.<subdomain>/ingest`.

---

## 5. First test: push ONE conversation

Pick a conversation that has images:

```bash
cd ~/Documents/GitHub/LifeAlbum/apps/wechat-ingester
./wci hydrate -msgdir "$BASE/msg"      # lists conversations; copy a hash with images (the 'need'/'full' columns)
```

If `hydrate` flags the chat as thumbnail-only (images not downloaded), open that
chat in WeChat desktop first and let it load (or run
`scripts/hydrate-wechat.applescript`), then re-check.

Push just that conversation (DBs ride along so all text extracts; only this
chat's media is bundled, so the upload stays small):

```bash
./wci push -keys ~/.config/wxcli/config.json \
  -dbdir "$BASE/db_storage" -msgdir "$BASE/msg" -owner "$OWNER" \
  -imageaes "<KEY from wxkey>" -imagexor "<XOR from wxkey>" \
  -suffix "<conversation-hash>" \
  -endpoint http://gen8:8787/ingest -token "$WCI_TOKEN"
```

Expected output:

```
bundle: /tmp/wci-bundle-XXXX.tgz (… MiB)
ingested on node: 148 conversations, NNNNN messages; media X stored (Y wxgf)
```

---

## 6. Verify + view on cPhone

On gen8, look at the manifest the node wrote:

```bash
ssh pi@gen8 'f=$(ls ~/wechat-archive/conversations/*.json | head -1); \
  echo "$f"; grep -oE "\"lepan_url\": \"[^\"]+\"" "$f" | head'
```

Each media entry carries a durable link:
`https://lepan.org/ipfs/<cid>?name=<file>&n=<node-id>`.

- Open one link in a browser → the LePan "Open in LifeDrive" page.
- On **cPhone**, open the same link (or tap **Open in LifeDrive**): the app
  imports the image by its IPFS CID and saves it to your node, then you can view
  it. That is the end-to-end confirmation — a WeChat image, decoded and pinned on
  your gen8 node, viewable on cPhone through a permanent link.

> The in-app, per-conversation WeChat browser is a later item (design doc §9).
> Today the archive is JSON manifests + the pinned attachments; verification is
> via the `lepan_url` links / import.

---

## 7. Full account (after the one-chat test passes)

Drop `-suffix` to back up the whole account. For the live account this ships
~3.9 GB of media to the node — your call (one household, as you noted):

```bash
./wci push -keys ~/.config/wxcli/config.json \
  -dbdir "$BASE/db_storage" -msgdir "$BASE/msg" -owner "$OWNER" \
  -imageaes "<KEY>" -imagexor "<XOR>" \
  -endpoint http://gen8:8787/ingest -token "$WCI_TOKEN"
```

Re-runs are incremental at the content level: the node's media store is
content-addressed, so identical images are stored once.

---

## Troubleshooting

| symptom | cause / fix |
|---|---|
| `serve: bundle has no keys.json` | pass `-keys ~/.config/wxcli/config.json` on `push` |
| ingest error mentioning `sqlite3` | install `sqlite3` on gen8 |
| images land as `wxgf`, not `jpg` | `ffmpeg` missing on gen8 (install it) or that image is undecodable → thumbnail preview is kept |
| `401 bad token` | the `-token` on `push` must equal gen8's `$WCI_TOKEN` |
| `ipfs add` / `pin` error | check `-leither /home/pi/demo/Leither` is the running binary |
| `curl …/healthz` refused from Mac | `serve` must bind `0.0.0.0:8787` (not `127.0.0.1`) for the LAN test, and gen8's firewall must allow 8787 on the LAN |
| `go: command not found` on gen8 | you don't need Go on gen8 — it runs the cross-compiled `wci-gen8` binary |

---

## Encrypted chats for the LePan apps (Synced → WeChat)

This path replaces node-side extraction for chat text: the computer extracts
and encrypts, and the node only stores ciphertext in your backup area
(format: `LIFEDRIVE_WECHAT_INGESTER.md` §8a). Media is not included yet.

1. **Enroll the node-side ingester once, as a device of your account.** On the
   phone: Settings → My devices → add a device, and share the invitation file
   to the node. On the node (its identity service listens on
   `127.0.0.1:4811`):

   ```bash
   ./wci enroll -invitation invitation.json -device ~/wci-device.json -label "WeChat backup"
   ```

   Approve "WeChat backup" on the phone when it asks; compare the code shown.
   Keep `~/wci-device.json` private; revoking the device in My devices ends
   its access.
2. **Serve with the device:** add `-device ~/wci-device.json` to `wci serve`.
3. **Push from the computer.** Put your chat-backup password on the first line
   of a private file, then:

   ```bash
   ./wci chat-push -keys ~/.config/wxcli/config.json -dbdir "$BASE/db_storage" \
     -owner "$OWNER" -password-file ~/.wci-chat-password \
     -endpoint http://127.0.0.1:18787/chat-ingest -token "$WCI_TOKEN"
   ```

   The first run creates the archive's `key.json` under
   `~/.lifealbum-wechat/chat/`; later runs reuse it and refuse a different
   password. Re-runs upload only conversations that changed.
4. **On the phone:** Synced → Chat backup → turn on **Back up WeChat**,
   then open **WeChat** and enter the same password once. The switch defaults
   to off until the phone writes it. For a deliberate first manual capture
   before turning it on, pass `-force` to `chat-push`.


### Keep the node receiver running (gen8)

The templates in `apps/wechat-ingester/scripts/` contain no credentials.
Build the updated receiver for gen8 (`GOOS=linux GOARCH=amd64 go build -o
/private/tmp/wci-gen8 .` from `apps/wechat-ingester`) and copy it to
`/home/pi/demo/wci` on the node. The service template uses the existing gen8
paths, runs as `pi`, and binds only to loopback. Adjust paths for another node.

Create `/etc/wci-serve.env` privately on gen8, owned by root with mode `600`,
containing `WCI_TOKEN=<the existing shared token>`. Do not paste the real token
into source, command history, or logs. Keep `device.json` private too.

After copying `wci-serve.service` to the node:

```sh
sudo install -m 644 wci-serve.service /etc/systemd/system/wci-serve.service
sudo systemctl daemon-reload
```

If a receiver is already running by hand, identify that specific `wci serve`
process and stop it before starting the unit; it owns the same listener.
Do not restart Leither. Then:

```sh
sudo systemctl enable --now wci-serve.service
sudo systemctl is-active wci-serve.service
curl --fail http://127.0.0.1:8787/healthz
```

### Hourly capture on the Mac

Install the Mac `wci` binary and `wci-chat-push.sh` in `~/.local/bin/`.
Create `~/.wci-chat.env` as a private shell configuration (mode `600`):

```sh
WCI_OWNER='<your account wxid>'
WCI_DBDIR='<absolute account path>/db_storage'
WCI_TOKEN='<the existing shared token>'
# Optional defaults:
# WCI_BIN="$HOME/.local/bin/wci"
# WCI_KEYS="$HOME/.config/wxcli/config.json"
# WCI_PASSWORD_FILE="$HOME/.wci-chat-password"
# WCI_STATE="$HOME/.lifealbum-wechat/chat"
# WCI_ENDPOINT='http://127.0.0.1:18787/chat-ingest'
```

The password file is private (mode `600`); its first line is the chat-backup
password already used for this archive. Preserve `WCI_STATE` across runs so
existing archives keep their salt and encryption key.

This setup uses the existing SSH tunnel to gen8:

```sh
ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=60 \
  -L 18787:127.0.0.1:8787 pi@100.79.13.15
```

Keep that tunnel running. The hourly job does not manage it; after a reboot
or disconnect, restore the tunnel. A future HTTPS endpoint can replace this
loopback URL. Do not send the token over an unencrypted remote HTTP connection.

Install the launch agent, replacing its literal `__HOME__` placeholder:

```sh
mkdir -p "$HOME/Library/LaunchAgents"
sed "s|__HOME__|$HOME|g" com.inoku.wci-chat-push.plist \
  > "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
```

The agent runs on load and every 3600 seconds while logged in; sleeping Macs
resume on the operating system's schedule. `chat-push` checks `/chat-control`
before reading the password or extracting anything. Off means no capture;
connection or invalid-control errors fail visibly rather than acting as off.
A legacy receiver returning `404` still means on for compatibility.

The switch is global for WeChat, across the user's configured computers.
Turning it off prevents future captures; a capture already running can finish.
After successful ingestion, the node writes `/WeChat/status.json`; pull to
refresh Synced to see its time and computer name without unlocking the chats.
Encrypted attachment capture is still pending: this archive path backs up chat
text, not attachments.


## Deployment validation record

The Mac → gen8 → cPhone encrypted chat-text flow and shared switch were
validated on 4 November 2026. See
[the deployment and validation record](WECHAT_BACKUP_VALIDATION_2026-11-04.md)
for results, the existing catalog repair, and remaining coverage limits.
