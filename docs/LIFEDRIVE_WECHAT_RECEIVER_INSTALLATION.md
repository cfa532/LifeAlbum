# LifeDrive bundled WeChat receiver

## One node installation

The normal LifeDrive release bundle now includes an encrypted archive receiver
beside the identity service. The existing Linux, macOS and Windows installers
already copy all identity assets. The identity service manages the receiver as
a child process, so users do not install another package or operating-system
service. The Mac ingester remains separate.

The release builds only `apps/wechat-ingester/cmd/receiver`. This target
contains encrypted archive transport, normal enrolled-device authentication,
backup upload, and control/status handling. It excludes WeChat database
extraction, key acquisition, media decoding and the private capture pipeline.
The workflow checks that dependency boundary before packaging. No WeChat
password, token, device credential, or publisher key is shipped.

This integration is source implementation for a future release. Existing
standalone receiver installations continue unchanged until explicitly migrated.

## First account setup

Installing LifeDrive supplies the receiver executable automatically. The
receiver remains inactive until the owner explicitly completes enrollment.
A computer cannot send archives until it has the private connection token and
its own WeChat capture prerequisites.

1. In LePan, open Settings → My devices and create a device invitation.
2. Transfer the invitation privately to the node operator.
3. Locate the installed identity directory and `state_dir` in its private
   identity configuration. Run as the identity-service user, using the binary
   matching the node platform:

   ```sh
   RECEIVER="<identity directory>/lifedrive-wechat-receiver-linux-amd64"
   STATE_DIR="<identity state_dir>"
   "$RECEIVER" -configure -config "$STATE_DIR/wechat-receiver.json" \
     -invitation "/private/path/invitation.json"
   ```

4. Compare the verification code and approve WeChat backup on the phone.
5. Setup creates private device and token files beside the configuration. The
   running LifeDrive identity service detects it within about five seconds and
   starts the receiver on loopback port 8787. There is no separate service
   installation or root authentication step for this receiver.
6. Supply the token and connection details privately to the Mac user. Follow
   the Mac ingester guide for keys, password, SSH tunnel and hourly capture.

The receiver checks that its enrollment belongs to the running LifeDrive node.
The bearer token stays in a private file instead of appearing in command-line
arguments. Removing the receiver configuration stops it; changing or re-running
configuration restarts only the receiver. Its stdin lifecycle pipe makes it
shut down when the identity service exits. An optional receiver failure does
not stop normal LifeDrive operations.

The current configuration supports one enrolled receiving account per node,
matching the existing household receiver. Multiple account archives belonging
to that same LePan user remain supported.

## Migrate an existing standalone receiver

Preserve the current device file, token, archive state and upload tags. Configure
the bundled receiver with those same paths:

```sh
"$RECEIVER" -configure -config "$STATE_DIR/wechat-receiver.json" \
  -device "/private/path/to/existing/device.json" \
  -token-file "/private/path/to/existing/token"
```

Stop and disable only the previous `wci-serve.service`, so it releases port
8787. The LifeDrive-managed receiver then starts automatically. Keep the Mac's
endpoint, token and encryption state unchanged. Do not restart Leither.

The bundled receiver accepts `/chat-ingest`, `/chat-control`, and `/healthz`.
The older raw-database `/ingest` endpoint is absent; that experimental path
remains in the private ingester.

## Phone feature setup

Settings → Auto sync now has a WeChat toggle, initially off for each phone's
account scope. Off hides WeChat from Synced. Enabling it:

1. Preserves the user's shared Back up WeChat setting. Showing archives on a
   second phone does not pause backups already enabled by the first phone.
2. Searches the complete Files listing for any supported WeChat guide filename,
   including guides moved into subfolders.
3. If any edition exists, leaves all guides unchanged. It does not fill in a
   missing second language or overwrite an edited guide.
4. Otherwise creates `WeChat Backup Guide.md` and the current app language
   edition for Simplified Chinese, Traditional Chinese, or Japanese. English
   users receive one English file.
5. Shows WeChat in Synced, where the user can enable Back up WeChat after setup.

Turning the settings toggle off hides the entry only on that phone. Guides,
archives and the shared capture setting are retained. Pause capture explicitly
with Back up WeChat in Synced; that setting applies to the same LePan user's
configured computers, whichever phone changed it.

Matching guide content is bundled in iOS and Android. The known filenames are
`WeChat Backup Guide.md`, `微信备份使用指南.md`, `微信備份使用說明.md`, and
`WeChat バックアップガイド.md`.

These Files guides cover the user's actions: open the signed Mac app, add a
profile for WeChat or WeChat2, connect LePan, enable backup when ready, and read
or delete backed-up chats. The app manages private configuration and schedules;
see `apps/wechat-ingester/README.md` for prerequisites and platform limits.
Server recovery commands remain here and in `LEPAN_WECHAT_BACKUP_USER_MANUAL.md`.
Updating bundled text does not overwrite a guide already saved in Files.

## Remaining platform work

Windows receiver and identity targets are cross-compiled by the release
workflow. Windows installation, child-process lifecycle and capture still need
real Windows development and testing before claiming end-to-end support.
Encrypted attachment capture also remains pending.
