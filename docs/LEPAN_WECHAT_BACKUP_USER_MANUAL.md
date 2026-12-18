# LePan WeChat backup setup and user manual

Updated 5 November 2026.

Back up WeChat chats and locally available attachments stored on your Mac to your own LePan node, then
read it in LePan on your phone. The Mac encrypts the archive with a chat backup
password before uploading it. On the phone, **Synced → Chat backup** controls
whether the configured Mac backs up hourly.

This is an early feature with manual setup. Use app and ingester builds that
include the WeChat backup switch; an older installed app may not show it.
The instructions below cover a Mac and a LifeDrive node. The standard
LifeDrive installer includes the node receiver; Mac capture remains separate.
The bundled receiver still needs account enrollment; enabling the phone
feature does not complete the Mac setup.

**Windows still needs development and testing.** Windows setup is not ready for
users. Its required work is recorded under [Windows development and testing](#windows-development-and-testing).

## What is included

- Chat text available in the chosen WeChat desktop account, including
  conversation names, senders, and message times.
- A conversation list on the phone, with search and earlier months loaded on
  demand.
- Locally available owner, contact, group, and sender avatars, encrypted in a
  separate reusable avatar file. Each avatar is compressed to at most 200 KB;
  there is no avatar-count or aggregate-size limit.
  A missing local avatar uses the usual placeholder and does not stop backup.
- A shared backup switch and the last successful ingest time and computer name.

Photos, videos, documents, and cached voice recordings are captured and encrypted
on the Mac. Original WeChat `.dat` image files are preserved too. With the
separate image key saved privately on the Mac, compatible images also receive
viewable previews. Database keys, the image key, and the backup password stay
off the node.

The first backup uploads recent chat months and their attachments first, then
works backward through older history. Previously backed-up months stay visible
when an existing archive is updated. Unlinked cached files are retained in the
complete attachment gallery after the remaining files finish uploading.

To view an attachment in the updated iOS or Android app:

1. Open Synced → WeChat, unlock the archive if prompted, and open a chat.
2. Tap a photo or attachment bubble to open it. Use the share button to export it.
   Pull down at the top of a chat to load one earlier month. Pull up at the
   bottom to fetch newer backed-up messages.
   The “Load earlier messages” button also adds one earlier month. Each history
   load has no fixed message-count cap. Already loaded history stays visible.
3. Use the paperclip on the conversation list, or a chat's menu → Attachments,
   to browse backed-up attachments. Pull to refresh after another month completes.
4. Photos open and share as regular decoded images; there is no separate
   original-file download. Raw WeChat `.dat` containers stay in the backup.
   Documents keep their filename and file type so the phone can offer a suitable
   app, such as PowerPoint. Some voice formats (SILK) are preserved for export
   but have no in-app playback decoder yet.

Previously opened chat lists, loaded messages, and attachment galleries appear
from the local cache when reopened, then refresh in the background. Conversations
keep their loaded history and scroll position. After restarting the app, it
restores encrypted cached pages before contacting the node. Pull down to load earlier history; pull up at the bottom to check
for newer backed-up messages. Clearing the cache or signing out removes these
local snapshots; your backup on the node stays intact.

An unavailable attachment label means no matching source file was found on this
computer. Open the original message in WeChat and download it there, then run
another capture. Disabling WeChat's “open folder” action does not prevent the
helper from reading permitted local caches and their file-mapping database.

Only history present on the computer can be captured. If older messages exist
only on the phone, use WeChat's own migration or backup tools to make that
history available on the computer first. LePan cannot recover history that
WeChat has already removed from every source.

## Show WeChat and obtain the setup guides

1. Open LePan → Settings → Auto sync and turn on WeChat.
2. If no WeChat guide exists in Files, the app adds English and the current app
   language edition. If any edition already exists, all guides are left alone.
3. WeChat appears under Synced → Chat backup, with Back up WeChat off. Complete
   node and Mac setup before enabling that second switch.
4. Turning WeChat off in settings pauses capture and hides its Synced entry.
   Existing archives and guides remain available in storage.

## Before you start

You need:

1. Your own LePan node with its identity service running, and a phone already
   connected to your account on that node.
2. A Mac with the intended WeChat account and its local chat databases.
3. The private Mac `wechat-ingester` build, named `wci`. The node uses the
   encrypted-only receiver bundled with LifeDrive.
4. WeChat database keys obtained locally using the external `wxkey` helper,
   normally saved in `~/.config/wxcli/config.json`.
5. `sqlite3` available to the Mac capture process. The wrapper searches
   `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, and `/bin`.
6. A chat backup password and a separate shared connection token.

Database key extraction is a separate prerequisite. The current macOS method
requires a one-time SIP change and a helper setup; the phone switch does not
perform this. Follow the maintained helper instructions with the person setting
up the Mac. See the [ingester key acquisition notes](../apps/wechat-ingester/README.md#key-acquisition)
for the project's current integration reference.

The three credentials have different purposes:

| Credential | Purpose | Location |
| --- | --- | --- |
| WeChat database keys | Read your local WeChat history | Mac only |
| Chat backup password | Encrypt and unlock the archive | Private Mac password file; entered on each phone |
| Connection token | Allow the Mac to contact the receiver | Private Mac and node configuration files |

Keep the password available in your password manager. A new phone needs it to
unlock the archive. Preserve the Mac's archive state folder as well; setup does
not include a password-change or recovery workflow.

## Prepare the LifeDrive node

1. Install or upgrade LifeDrive to a release containing the bundled encrypted chat receiver. A separate WeChat receiver installation is no longer required. The Mac capture helper remains a separate installation.
2. On the phone, open Settings → My devices, add a device and transfer its invitation privately to the node administrator.
3. On the node, run the following command as the LifeDrive service user. Replace the two directory placeholders with this node's installed identity directory and the `state_dir` from its private identity configuration. Choose the receiver filename matching the node platform; Linux AMD64 is shown here.

```sh
RECEIVER="<LifeDrive identity directory>/lifedrive-wechat-receiver-linux-amd64"
STATE_DIR="<identity configuration state_dir>"
"$RECEIVER" -configure -config "$STATE_DIR/wechat-receiver.json" \
  -invitation "/private/path/invitation.json"
```

4. Compare the verification code on the node and phone, then approve WeChat backup on the phone. The command creates a private device file, token file and receiver configuration. LifeDrive starts the receiver automatically within about five seconds.
5. The administrator privately supplies the connection token and node SSH address to the Mac user. Keep the token file private; do not paste its contents into chat or source code. An old standalone `wci-serve.service` must be stopped once when migrating to the bundled receiver so it releases port 8787. Do not restart Leither.

The token file is normally `wechat-token` beside `wechat-receiver.json`. For an existing receiver, the administrator can configure the bundled receiver with `-device <existing device.json> -token-file <existing token file>` instead of `-invitation`, preserving its archive and enrollment.

## Prepare the Mac

In System Settings → Privacy & Security → Files & Folders → WeChat Backup, allow access
to WeChat. This scoped file permission is separate from SIP and must be granted
by you. Routine backups read saved keys; an `operation not permitted` error
opening a database does not call for disabling SIP. If the access switch turns
off immediately after a helper update, have the administrator install a
consistently Developer ID-signed `WeChat Backup.app` at
`~/Applications/WeChat Backup.app`, reopen System Settings and grant its
WeChat access again. Signing alone does not grant access.

### Choose the account and its database folder

The normal account location is:

```text
~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/<account folder>/db_storage
```

Choose the account explicitly if several are present. Its folder may end with
an extra suffix, for example `wxid_example_abcd`; the owner value is the actual
WeChat ID, for example `wxid_example`, without that folder suffix.

Confirm that the chosen folder contains the account's contact and message
databases and that the key file belongs to that account. Keep WeChat signed
into the intended account when acquiring or refreshing its database keys.

### Save the private configuration

Copy the wrapper from the LifeAlbum checkout:

```sh
install -m 700 apps/wechat-ingester/scripts/wci-chat-push.sh "$HOME/.local/bin/wci-chat-push.sh"
umask 077
touch "$HOME/.wci-chat.env" "$HOME/.wci-chat-password"
chmod 600 "$HOME/.wci-chat.env" "$HOME/.wci-chat-password"
```

Open `~/.wci-chat-password` in a private editor and put your chosen chat backup
password on the first line. This is separate from your WeChat login password.

Open `~/.wci-chat.env` in the editor and fill in:

```sh
WCI_OWNER='wxid_example'
WCI_DBDIR='/Users/yourname/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_example_abcd/db_storage'
WCI_TOKEN='<the same shared connection token as the node>'
WCI_KEYS="$HOME/.config/wxcli/config.json"
WCI_PASSWORD_FILE="$HOME/.wci-chat-password"
WCI_STATE="$HOME/.lifealbum-wechat/chat"
WCI_ENDPOINT='http://127.0.0.1:18787/chat-ingest'
```

Replace all example values. Use the full database path; a quoted `~` inside a
path does not expand. This is shell configuration, so use shell quoting if a
value contains an apostrophe or other special characters. Preserve `WCI_STATE`
when moving or reinstalling the capture tool.

### Connect the Mac to the node

For a manual SSH tunnel over Tailscale, run this in a separate Terminal window:

```sh
ssh -N -C -o ExitOnForwardFailure=yes -o ServerAliveInterval=60 \
  -L 127.0.0.1:18787:127.0.0.1:8787 pi@100.79.13.15
```

Use your own node's SSH user and address if different. Leave the connection
open while backing up. The loopback HTTP address in the configuration travels
inside this encrypted tunnel. Do not replace it with remote plain HTTP.
The automatic tunnel also uses `-C`. This compresses the list of files the
Mac sends for comparison on every backup. Encrypted attachments themselves
benefit little from compression.

If the private network stalls during attachment uploads and the node already
has a direct SSH connection, you can use that connection for the same tunnel.
Use an SSH host alias configured with the existing SSH port and trusted host
key. Keep both ends of the forward on loopback. Leave the receiver private.

The hourly job does not establish this tunnel. After a Mac restart or a lost
connection, reconnect it. The node must be reachable over the network used by
SSH; the example address requires access to that private network.

### Reconnect the tunnel automatically

For a Mac dedicated to hourly capture, install the companion tunnel agent once
from the LifeAlbum checkout. First close any manually started tunnel using
local port 18787. Replace the example SSH destination for another node:

```sh
umask 077
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
touch "$HOME/Library/Logs/wci-tunnel.log" "$HOME/Library/Logs/wci-chat-push.log"
chmod 600 "$HOME/Library/Logs/wci-tunnel.log" "$HOME/Library/Logs/wci-chat-push.log"
sed -e "s|__HOME__|$HOME|g" -e 's|__SSH_DESTINATION__|pi@100.79.13.15|g' \
  apps/wechat-ingester/scripts/com.inoku.wci-tunnel.plist \
  > "$HOME/Library/LaunchAgents/com.inoku.wci-tunnel.plist"
launchctl bootstrap "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.inoku.wci-tunnel.plist"
```

The SSH key and host trust must already allow a normal connection without a
password prompt. This agent reconnects after connection failures and starts
when you log in. It requires the node's private network to be reachable. With
this agent installed, there is no need to keep a manual tunnel Terminal open.
Connection errors go to `~/Library/Logs/wci-tunnel.log`; capture results go to
`~/Library/Logs/wci-chat-push.log` after the hourly agent is installed.

## Make the first backup

1. On the phone, open **Synced → Chat backup** and turn on **Back up WeChat**.
   The switch starts off until you enable it. It applies to all configured
   computers backing up WeChat to this account.
2. On the Mac, with the tunnel connected, run:

   ```sh
   "$HOME/.local/bin/wci-chat-push.sh"
   ```

3. Wait for extraction, encryption, and upload to finish. Large histories take
   longer; do not close the connection during the upload.
4. On the phone, pull to refresh **Synced**. Look for a backup time and the
   Mac's name in **Chat backup**. Open **WeChat** and enter the chat backup
   password when asked.
5. Open a conversation and check some recent and older messages. Use
   **Load earlier messages** to browse earlier months when available.

Each phone keeps the derived archive key in secure storage after unlocking.
The backup status is readable before unlocking. The displayed time records a
successful ingest, including a run with no new messages; it does not mean all
history or attachments from your phone were captured. Archive publication may
finish shortly after the upload, so refresh again if the chats are not yet listed.

## Enable hourly backups

After the first backup succeeds, install the launch agent from the LifeAlbum
checkout on the Mac:

```sh
mkdir -p "$HOME/Library/LaunchAgents"
sed "s|__HOME__|$HOME|g" \
  apps/wechat-ingester/scripts/com.inoku.wci-chat-push.plist \
  > "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
launchctl bootstrap "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
```

Install the agent once. It runs when loaded and approximately hourly while your
Mac user is logged in. A sleeping or disconnected Mac cannot meet an exact
hourly schedule. Keep the Mac awake when you need a capture to complete, and
keep its connection to the node available. You can run the wrapper manually
at any time to see capture results or errors.

## Daily operation steps

Complete the setup above before following these steps. The phone controls the
backup setting; the configured Mac performs the capture. Turning on the switch
does not install or start the Mac helper by itself.

### Start or resume automatic backup

1. Log in to your Mac and make sure the intended WeChat account has the chat
   history you want to save.
2. Connect the Mac to the node using the SSH tunnel described above. Leave
   that Terminal window open.
3. On the phone, open **LePan → Synced**.
4. Find **Chat backup** and turn on **Back up WeChat**. Wait for the switch
   change to finish. If an error appears, resolve it before continuing.
5. Leave the configured hourly job loaded on the Mac. Its next run reads the
   switch and begins a backup if it is on.
6. After the next run, pull down on **Synced** to refresh. Check **Last backup**
   and **Computer** for the latest successful ingest.

Enabling the switch does not immediately trigger a capture. To capture now,
follow the next procedure.

### Run a backup now

1. On the phone, confirm **Synced → Chat backup → Back up WeChat** is on.
2. On the Mac, confirm the SSH tunnel is connected.
3. Open another Terminal window and run:

   ```sh
   "$HOME/.local/bin/wci-chat-push.sh"
   ```

4. Leave this command running until it finishes. If it reports that backup is
   off, refresh the phone's switch setting and try again. If it reports an
   error, use the troubleshooting table below.
5. On the phone, return to **Synced** and pull down to refresh.
6. Check that **Last backup** advances and **Computer** shows the expected Mac.
   Open **WeChat** to check the uploaded conversations; publication can take
   a little longer than the upload.

There is currently no **Back up now** button on the phone for WeChat. The
phone's photo or file **Sync now** controls do not start this Mac capture.

### Check backup status

1. Open **LePan → Synced** and pull down to refresh.
2. Under **Chat backup**, read the **Back up WeChat** switch. On means future
   scheduled captures are enabled; it does not mean a capture is running.
3. Read **Last backup** and **Computer**. These describe the latest successful
   ingest reported by the node and are available without the archive password.
4. If **No WeChat backup yet.** appears, complete the first backup procedure.
   If an error appears instead, restore the node connection and refresh.
5. If the time remains old, run a backup manually on the Mac to see its result.

The phone currently shows the last result, rather than live extraction or
upload progress. A new timestamp may also represent a run with no new messages.

### Unlock and read conversations

1. Open **LePan → Synced → Chat backup → WeChat**.
2. If the archive is locked, tap **Enter the chat backup password** for the
   archive you want to open.
3. Enter the password chosen on the Mac and tap **Unlock**. Passwords are
   case-sensitive. Use the archive password, not the connection token or your
   WeChat login password.
4. Tap a conversation in the list to read its backed-up messages.
5. Scroll through the loaded messages. When available, tap **Load earlier
   messages** to load another earlier month. Repeat to go further back.
6. Use the back control to return to the conversation list.

If several accounts or computers contributed archives, you may be asked to
unlock each archive separately. A new phone must also unlock its archives.
This reader displays saved history; it does not send messages to WeChat.

### Find a conversation

1. Open the unlocked WeChat conversation list.
2. Find **Search chats**. On iOS, pull down within the list if the search field
   is not visible.
3. Enter a contact name, group name, or words from the latest message preview.
4. Tap a matching conversation to open it.
5. Clear the search text to return to the full list.

Search filters conversation names and their latest message previews. It does
not search every message in the complete archive.

### Pause and resume capture

1. Open **LePan → Synced → Chat backup**.
2. Turn off **Back up WeChat** and wait for the change to finish.
3. Leave existing archives in place; they remain available to read. A capture
   that already started can finish, but subsequent scheduled runs skip capture.
4. To resume, turn the same switch on again.
5. Wait for the next hourly run, or follow **Run a backup now**, then refresh
   the phone's status.

The setting applies to every configured WeChat capture computer using this
account. Pausing on one phone is not a setting for only that phone.

### Continue after a restart or lost connection

1. After restarting the Mac, log in to the user account where the helper and
   launch agent were installed.
2. If you installed the companion tunnel agent, let it reconnect. Otherwise,
   reopen the SSH tunnel manually. The capture job itself does not establish
   the connection.
3. If the node also restarted, its installed receiver service should start
   automatically. If the tunnel connects but backup still fails, ask the node
   administrator to check `systemctl is-active wci-serve.service`.
4. Confirm **Back up WeChat** is still on in the phone app.
5. Run the Mac wrapper once manually and check its result.
6. Pull to refresh **Synced** on the phone and check the new backup time.

You do not need to enroll the receiver again or reinstall the launch agent
for a normal restart. Preserve the existing password file, key file, and
archive state folder.

## Pause or remove backups

Turn off **Back up WeChat** on the phone to prevent subsequent captures. An
already running capture can finish. Existing archives stay available.

To stop the hourly Mac job completely:

```sh
launchctl bootout "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
```

To remove the receiver's account access, revoke **WeChat backup** under
**Settings → My devices**. Revocation does not delete already stored backups.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| No WeChat entry in Synced | In Settings → Auto sync, enable WeChat on a supported LePan build. Connect to your node to finish guide setup. |
| Switch cannot load or save | Check the phone's node connection and account access. The control setting is stored on the node. |
| `Back up WeChat is off; nothing to do.` | Enable the switch on the phone, then run the wrapper again. |
| Connection refused or control request fails | Reconnect the SSH tunnel and check that `wci-serve.service` is active on the node. |
| Timeout on `/chat-plan` | Check the Mac's connection to the node and the node's catalog response time. The deadline covers both sending the file list and comparing it. Updated helpers allow ten minutes and log the size and duration of requests taking ten seconds or longer. |
| `401 bad token` | Make the private Mac and node token values match; restart only the receiver service after changing its configuration. |
| Missing database or decryption failure | Recheck the account folder and database keys. WeChat updates or account changes may require refreshing the keys. |
| Wrong archive password | Use the password originally chosen for that archive. Changing the Mac password file does not reset existing archive encryption. |
| Backup time is old | Run the Mac wrapper manually to see the error; check login, sleep, tunnel, and switch state. |
| Older messages are absent | Check whether those messages exist in the selected desktop account; migrate them using WeChat if needed, then capture again. |
| Attachment does not open | Wait for its month to finish uploading, refresh the chat, and retry. Download missing originals in WeChat on the Mac. `.dat` previews need the separate image key; SILK voice files can be exported. |

## Windows development and testing

**Required follow-up: develop and test the complete Windows workflow before
advertising Windows support.** Existing platform discovery code and a possible
key-extraction approach are not a validated Windows setup.

The Windows work must cover:

- WeChat version and account discovery, local database paths, and key
  acquisition on a real Windows installation.
- Windows builds, SQLite availability, paths with spaces and non-ASCII
  characters, and local file permissions.
- Local extraction and archive encryption, upload, and reopening that same
  archive on both iOS and Android.
- A Windows background job, including hourly scheduling, sign-in, restart,
  sleep and wake, connection recovery, and visible failure reporting.
- The shared on/off switch, no-capture behavior while off, backup status,
  repeated captures, and preservation of the archive's encryption state.
- User installation, update, removal, and a Windows-specific user guide.

## Technical references

- [WeChat feature design](LIFEDRIVE_WECHAT_INGESTER.md)
- [Developer setup and end to end runbook](WECHAT_INGESTER_E2E_RUNBOOK.md)
- [Ingester implementation notes](../apps/wechat-ingester/README.md)

## Attachment setup notes for the administrator

The attachment-capable receiver and native reader must be installed together.
`chat-push` captures all available files below the selected account's `msg`
directory, maps messages with the current hardlink database, and retains cached
voice payloads from the message media databases. It does not depend on WeChat's
“open folder” menu. The private archive state keeps source receipts, and each
encrypted pack until the node has stored it, so interrupted transfers can resume
without starting over. Packs the node has stored are then removed from the Mac.

The separate image key can be read from a private JSON file via
`-image-key-file FILE`, or automatically from `<account-state>/image-key.json`.
The file must be owner-only (mode 600), with `key` and `xor_key` fields. Never
paste the values into chat, command arguments, logs, or the node. Recent
[wxkey releases](https://github.com/r266-tech/wxkey/releases) support deriving the
image key from the local `kvcomm` cache; validate it against local photo headers.
This is separate from initial database-key acquisition and needs no further SIP
change when the database keys are already saved.

The scheduled Mac agent checks the switch once a minute, starts after observing
it enabled, then captures hourly while enabled. The manual wrapper invocation
still starts a capture immediately. Off pauses subsequent upload batches;
encrypted packs the node has not stored yet are kept for resuming.

For a saved encrypted snapshot, `wci chat-send -snapshot DIR -endpoint URL
-token-file FILE` resumes upload. `wci chat-verify -snapshot DIR -owner WXID
-state DIR -password-file FILE -endpoint URL -token-file FILE` reads every pack
back from the node and verifies reconstructed file sizes and SHA-256 checksums.
An upload acknowledgement confirms durable node staging; background catalog
publication may still be pending. Do not describe an interrupted upload or an
unverified archive as complete.
