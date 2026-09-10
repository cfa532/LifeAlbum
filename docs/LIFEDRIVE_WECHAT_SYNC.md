# WeChat integration: closed after device verification

Status: removed from the project at the user's request on 2026-09-10.
WeChat is not an implemented or planned LifeDrive sync source. This record
replaces the earlier implementation plan so its assumptions are not reused.

## What we discovered

On the user's iPhone running WeChat 8.0.76, the backup route is:
Settings → Chat history management → Backup and restore → Back up elsewhere
→ External storage device.

The final instruction screen explicitly requires external storage to be
plugged into the phone's charging port. It lists USB sticks, portable drives,
SD cards and TF/microSD cards. Its wording is:

> 需保证已将外部存储设备（如 U 盘、移动硬盘、SD 卡、TF 卡等）插入手机的充电口。

![WeChat requires storage connected to the charging port](images/wechat-external-storage-2026-09-10.png)

The system Files picker displayed LifeDrive, and the user could browse it and
create folders. Nevertheless, WeChat rejected multiple selected folders and
the LifeDrive root with **所选位置不正确** (the selected location is incorrect).
Changing folders did not solve the problem. A Files provider appearing in the
picker does not establish that the calling app accepts it for backups.

Separately, the installed LifeDrive provider passed synthetic physical-device
checks for a new 256 KiB upload, a 512 KiB content replacement and a 256 KiB
node-created download, all verified byte-for-byte. Those checks prove ordinary
Files transfers, not WeChat backup compatibility. No WeChat backup or restore
succeeded through this integration.

The earlier assumption that WeChat exposes its own files under **On My iPhone**
was also disproved for the installed version. A folder of manually exported
attachments can be handled by ordinary selected-folder sync and does not
justify a dedicated WeChat source.

## Removal and retained functionality

- Removed the WeChat toggle, consent/help, folder picker and destination from
  Auto sync, together with its bookmark settings and background work within
  the foreground sync loop, stat cache and dedicated transfer logic.
- Removed WeChat from the implemented source registry and default Synced list.
  Photos and Files are the remaining built-in sources.
- Old source-specific preference keys are ignored and dropped when the active
  identity's preferences are saved. Existing Photos/Files settings, receipts
  and destination remain intact. No old folder consent becomes Files consent.
- Existing node files and archives are not deleted. An old archive directory
  remains discoverable through the generic archive browser when present.
- Kept the general LifeDrive Files provider and the node's version-checked
  file updates. Removed WeChat prompts and pending acceptance tasks from them.
- No replacement WeChat adapter, computer-backup automation or workaround is
  planned as part of this work. Manually exported files remain ordinary files.

The [Files provider record](LIFEDRIVE_IOS_FILES_PROVIDER.md) documents the retained
implementation and its transfer validation. The screenshot and device results
above apply to the tested version; they are not a claim about every future
WeChat release or its private implementation.

## Removal validation

The signed iOS app and embedded Files extension compile successfully. The
updated app was installed over the existing cPhone installation on 2026-09-10
at 17:53 Taipei time. No tests were run for this removal; the archive-check
expectations were updated to Photos/Files defaults and generic discovery of
pre-existing archives. Static review found no remaining WeChat sync code or
controls. The unrelated QR-scanner comparison comment is not an integration.
