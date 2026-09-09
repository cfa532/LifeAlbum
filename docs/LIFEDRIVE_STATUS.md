# LifeDrive implementation and staging status

Last verified: 2026-09-09. This page separates the current development build from
the published installer and older session snapshots. See the
[documentation index](README.md) for architecture, runbooks and historical evidence.

## Deployment boundary

| Component | Last verified state |
|---|---|
| Published installer baseline | `@inoku/lifedrive` 0.7.21; see [September 8 release verification](LIFEDRIVE_SESSION_2026-09-08.md#completed-release-verification) |
| MiniPC MApp | Published version `172`, reporting LifeDrive 0.7.21; unchanged by the September 9 binary/UI follow-ups |
| MiniPC identity service | Development build with native quota handling, corrected usage, shared video posters and device self-renaming |
| iOS development app | Signed build installed in the paired iPhone 17 simulator |
| Physical iPhone | Earlier pairing build installed; latest Settings, file-operation and poster changes were not installed there in this session |

September 9 changes are not a new public installer release. Replacing the
identity binary restarted only `lifedrive-identity.service`; Leither was not
restarted. Follow the [release runbook](LIFEDRIVE_NPM_INSTALLER_RELEASE.md) when
publishing a user-installable upgrade.

Final MiniPC identity binary SHA-256:
`4f4c271fa2fc88045df770d979ffc1465cee1035060b56e86c7de053fa28eb45`.
The previous binary is retained under
`/mnt/tweet/tweet/lifedrive-identity/device-name-upgrade.7DxrlY/previous`.
Observed identity-service PID: `2947410`; unchanged Leither PID: `2774643`.
These are verification snapshots, not permanent process identifiers.

## Implemented behavior

- All allowlisted identity-service operations avoid nested `RunMApp` calls.
  Only the startup compatibility probe calls the MApp before serving requests.
- Quota changes preserve unrelated configuration and report a required Leither
  restart. Usage comes from Leither's entire repository; missing statistics are
  unavailable rather than zero.
- Folder creation, rename, move, copy and deletion update iOS Files
  optimistically. Failures restore affected items; stale listings cannot overwrite
  pending edits. Copy retains success feedback. Rename, move and deletion are
  silent on success. Folder context menus omit Open.
- Settings groups **Device name**, Node and LifeDrive under **This phone**, and
  **Username**, Used and Limit under **Storage**. Profile and About are absent.
  Editable values use Save/Cancel sheets. Device names persist locally, synchronize
  with My devices and preserve identity keys. Ordinary devices can rename
  themselves; other-device management remains restricted.
- Shared posters are generated on the node and cached by drive/content ID.
  Devices fetch the same small JPEG without opening or downloading the video.
  FFmpeg and cache limits are described in the
  [service guide](../apps/lifedrive-identity/README.md#shared-video-posters).

See the [iOS guide](../apps/lifedrive-ios/README.md) for current UI behavior. The
[UI specification](LIFEDRIVE_UI_SPEC.md) distinguishes the current iOS contract
from broader Phase I targets.

## Evidence and remaining verification

| Area | Recorded verification | Remaining boundary |
|---|---|---|
| Native quota and usage | User confirmed quota updates; production readback reported about 184.47 GB; binary/health matched | Usage is repository-wide, not drive-only |
| Settings editors | Live simulator keyboard, validation, Save/Cancel, quota refusal and restart-toast checks | About/profile checks describe an earlier UI; see the [Settings record](LIFEDRIVE_IOS_SETTINGS_VERIFICATION_2026-09-09.md) |
| Device name | Saved in Settings, reflected in My devices, retained after relaunch, restored through My devices | Failure and non-manager-device interactions were not exercised |
| Video posters | Five real videos, identical cached JPEGs from fresh clients, head/tail-index and short-clip fixtures | No two-physical-device enrollment test; see the [poster record](LIFEDRIVE_VIDEO_POSTERS_2026-09-09.md) |
| Optimistic file operations | Signed build/static review; user accepted the behavior | No dedicated automated regression suite; broader failure/concurrency coverage remains |

Acceptance remains for browser approval, invitation sharing, revocation during
transfers, multi-user isolation and interrupted enrollment/recovery. Automatic
background sync and social-app adapters are future work. The MApp and native
service have no automatic implementation-parity check. The private release workflow
token was last recorded as unconfigured; verify or repair it for the next release.
