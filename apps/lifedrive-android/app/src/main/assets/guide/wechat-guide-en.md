# WeChat backup setup and operation

## Enable the feature on your phone

1. Open LePan → Settings → Auto sync and turn on WeChat.
2. WeChat now appears under Synced → Chat backup. Its Back up WeChat switch remains off.
3. Complete the node and Mac setup below before turning on that second switch.

Enabling this feature creates this English guide and an edition in the app's language when available. If any WeChat guide already exists in Files, no guides are created or replaced. Turning the settings toggle off hides WeChat from Synced and pauses capture; existing archives and guides remain.

## What is backed up

The Mac captures chat text, photos, videos, documents, and cached voice recordings available in the selected desktop account. It encrypts them with your chat backup password before uploading; the node receives no database keys, image key, or backup password. Each phone unlocks the archive once and securely retains its derived key.

Recent chat months and their required attachments sync first, followed by older months. Already backed-up history remains visible during updates. Tap an attachment in a chat, or use the paperclip to browse the complete attachment gallery after backfill finishes. Missing originals must first be downloaded in WeChat on the Mac. SILK voice files are preserved for export; in-app playback is not yet available.

Photos open and share as regular decoded images. There is no separate original-file download; raw WeChat containers stay in the backup. Documents keep their original filename and file type so the phone can offer a suitable app.

Previously opened chat lists, messages, and attachment galleries are cached and shown again before background refresh. Conversations keep their loaded history and scroll position. Cached pages are stored encrypted and restored after an app restart. Clearing the cache or signing out removes these local copies; the backup on the node remains.

In a chat, pull down at the top to load one earlier month. Pull up at the bottom to fetch newer backed-up messages. The button at the top also loads earlier messages. Normal app updates retain the encrypted chat cache; restarting rebuilds only the in-memory cache.

Original `.dat` image files are preserved. Viewable decoded previews require the separate image key saved privately on the Mac. Cached owner, contact, group, and sender avatars are encrypted separately and reused across chat updates. Each avatar is compressed to at most 200 KB, with no count or combined-size limit.

Windows capture still needs development and testing. These computer instructions apply to macOS. History that exists only on your phone must first be made available on the computer using WeChat's own migration tools.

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

1. Install the signed `WeChat Backup.app` in `~/Applications/` and the separate `wci-chat-push.sh` wrapper in `~/.local/bin/`. The helper remains a separate Mac installation. Ensure `sqlite3` is available.
2. Choose the intended WeChat account and obtain its database keys locally using the external key helper. Key acquisition is not included in LifeDrive; the current macOS helper requires its own setup and a SIP change. Keep database keys on the Mac.

Before starting a backup, open System Settings → Privacy & Security → Files & Folders → WeChat Backup and allow access to WeChat. This permission is separate from SIP and must be granted by you. Routine backups read saved keys; a database-file “operation not permitted” error does not mean SIP must be disabled. If this permission will not stay on after a helper update, ask the installer administrator to use a consistently Developer ID-signed `WeChat Backup.app` bundle, reopen System Settings and renew the WeChat permission.

3. Save the chat backup password on the first line of `~/.wci-chat-password`. Keep it in your password manager too. This is separate from your WeChat password and the connection token.
4. In a private editor, create `~/.wci-chat.env` with the following settings. Replace the example account, full database path and token. The owner is the actual WeChat ID without the account folder suffix.

```sh
WCI_OWNER='wxid_example'
WCI_DBDIR='/Users/yourname/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_example_abcd/db_storage'
WCI_TOKEN='<shared token from the node>'
WCI_KEYS="$HOME/.config/wxcli/config.json"
WCI_PASSWORD_FILE="$HOME/.wci-chat-password"
WCI_STATE="$HOME/.lifealbum-wechat/chat"
WCI_ENDPOINT='http://127.0.0.1:18787/chat-ingest'
```

5. Set both private files to permission mode 600. Preserve `~/.lifealbum-wechat/chat`; it holds the existing archive's encryption parameters. Changing the password file does not reset an existing archive's password.
6. Establish the encrypted connection to your node, replacing its SSH user and address:

```sh
ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=60 \
  -L 18787:127.0.0.1:8787 <user>@<node-address>
```

Leave this connection open. The local HTTP endpoint travels inside SSH; do not substitute a remote plain HTTP address. The companion `com.inoku.wci-tunnel.plist` can manage reconnection once configured with your node's address and existing SSH key.

## Make your first backup

1. On the phone, open Synced → Chat backup and turn on Back up WeChat.
2. On the Mac, with the node connection available, run:

```sh
"$HOME/.local/bin/wci-chat-push.sh"
```

3. Wait for the command to finish. On the phone, pull to refresh Synced and check Last backup and Computer.
4. Open WeChat, choose Enter the chat backup password and tap Unlock after entering the password chosen on the Mac.
5. Open a conversation. Use Load earlier messages for older months. Search chats filters conversation names and latest previews, not every message in the archive.

The configured Mac agent checks the switch every minute, starts a capture after observing it enabled, and then captures hourly while enabled. The phone's photo/file Sync now buttons do not run the WeChat helper.

## Enable hourly captures

After a successful first backup, install the supplied launch agent from the directory containing `com.inoku.wci-chat-push.plist`:

```sh
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
umask 077
touch "$HOME/Library/Logs/wci-chat-push.log"
sed "s|__HOME__|$HOME|g" com.inoku.wci-chat-push.plist \
  > "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
launchctl bootstrap "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
```

Install it once. The Mac must be logged in, awake and connected to the node. The agent checks the switch every minute and captures on enable, then about hourly; a sleeping Mac cannot keep an exact hourly schedule. Capture output is saved in `~/Library/Logs/wci-chat-push.log`.

## Daily operation and troubleshooting

- To back up now, keep Back up WeChat on and run the Mac wrapper manually.
- To pause, turn off Back up WeChat in Synced. An already running capture can finish. Turning off WeChat in Auto sync settings also hides its entry and pauses capture.
- To show WeChat again, enable it in Auto sync settings. Capture stays off until you turn on Back up WeChat in Synced again. Existing guides are preserved.
- After a restart, log in to the Mac and restore the tunnel, or let the configured tunnel agent reconnect. The node receiver follows the LifeDrive service automatically.
- If the backup time is old, check the computer's connection and run the wrapper to see the error. A connection failure must not be mistaken for backup being off.
- For a wrong-token error, check that the private Mac and node token values match. For database errors, check the selected account, paths and keys. For a password error, use the password originally chosen for that archive.
- Last backup records a successful ingest, including one with no new messages. It does not certify that the computer has every message from your phone. Refresh again if publication has not yet finished.
- Keep the archive password and state folder. A new phone must unlock the archive again. Removing receiver access in My devices does not delete backups already stored.
