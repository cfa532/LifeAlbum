# WeChat ingester — end-to-end test runbook (gen8)

Run this from the local project on the Mac. It deploys the ingester to the gen8
node and backs up one WeChat conversation's chats + images to LePan, then shows
how to view the result on cPhone. Everything is built from source; no prebuilt
binaries required.

gen8 is **linux/amd64**, Leither **V0.24.64** at `/home/pi/demo/Leither`.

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

# gen8 binary (linux/amd64)
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ./wci-gen8 .
```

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
4. **On the phone:** Settings → Chat apps → WeChat, then Synced → WeChat, and
   enter the same password once.
