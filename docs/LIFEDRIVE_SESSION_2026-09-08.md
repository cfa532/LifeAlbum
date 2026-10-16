# LifeDrive implementation record — 2026-09-08

> Superseded in part by the [2026-09-09 record](LIFEDRIVE_SESSION_2026-09-09.md).
> The interpreter deadlock diagnosed here for reads was found the next day to
> affect writes, uploads and health as well, and the pending acceptance checks
> below were overtaken by that work.

This records the session's implemented changes and deployment status. The initial documentation handoff was left uncommitted as requested; the subsequent deployment request authorized release `0.7.21`, now published. MiniPC is the deployment target until instructed otherwise.

## Implemented behavior

| Area | Result |
|---|---|
| Mobile-led setup | A node invitation binds a phone-generated device key and creates a separate user authority, personal drive File MiMei, and identity File MiMei. Reserved setup can resume on the same phone with the original invitation after its ten-minute expiry. |
| Multiple users | Each invited user receives their own identity and private drive. Invitations have no same-household requirement. Internal `household.*` names remain compatible with existing state. |
| Device management | Devices have independent credentials; the iOS list provides names, status, last activity, rename, removal, and management permission. Adding another device binds it to the existing user's drive after approval. |
| Browser pairing | **Pair a browser** offers a copyable/shareable node-hosted HTTP URL and a scanner. The browser creates a signed QR; phone approval enrolls its independent key and the browser opens the drive automatically. No invitation file is needed. |
| Other-device pairing | **Pair another device** creates an invitation and immediately presents the iOS share sheet. AirDrop, compatible social/messaging apps, and Save to Files are choices. The temporary attachment is released after sharing or dismissal; saving a persistent copy is optional. |
| Invitation feedback | Creating an invitation now displays progress and Cancel. The share sheet is driven by its actual attachment, addressing the empty first presentation caused by separate presentation and payload state. Interactive confirmation is still pending. |
| User invitation wording | **Invite another user** replaces **Invite a household member**. The account section is **People on this node**, and the setup link is **Set up users**. |
| Recovery UI | Removed recovery export, secret display/input, and the associated Files exporter. Another device manager can enroll a replacement. If none is usable, the intended recovery route is the node operator. A dedicated local repair command is not implemented; older backend recovery APIs/formats remain. |
| Direct node discovery | iOS no longer looks up or falls back through `gw.lepan.org`. It discards old gateway cache entries, resolves addresses through Leither public HTTP APIs, and verifies candidates with `GetVar("", "hostid")`. Concurrent lookups share work and use bounded requests. |
| Failure reporting | Cancellation and application refusals do not discard a working route. After a transport failure, a public node-identity probe distinguishes a reachable node with an unresponsive LifeDrive app from an unreachable node. |

The browser URL has this form, using the address resolved by the phone:

```text
http://<node-host>:<port>/entry?aid=<app-id>&ver=last&household=1&n=<node-id>
```

A LAN URL requires the browser to be on that network. This path loads the node's published application bundle. The browser keeps its key only in the current page; reloading or closing it requires pairing again. QR requests expire after ten minutes; approved browser devices expire after eight hours and start without management permission. The phone verifies the signed request and pinned node transport key before approval. See [browser pairing](LIFEDRIVE_QR_LOGIN.md) for the protocol.

## MiniPC setup and Leither fixes

- Corrected generated systemd `WorkingDirectory` quoting, validated installation paths, and added identity-service readiness checks.
- Corrected private-access validation: anonymous `MMOpen` may return a handle, while native `MFGetData` and `MFReaddir` return `1101:Permission denied`. Setup checks stored rights `0` and authenticated committed-data readback.
- Removed raw `/mm/…` HTTP status as an enrollment gate. Generic HTTP 500 is not a native MiMei permission response.
- First provisioning checks `mmversions` before opening `last`; runtime errors identify the failed operation and recognized timeouts. The exact cause of the earlier slow operation was not established.
- Confirmed public client and identity-service upstream calls use Hprose HTTP `/webapi/`. The exported `lapi.InitStubByUrl` helper is used only on the fixed local MApp-to-identity WebSocket connection. It is not the public HTTP client path. See [Leither API notes](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md#94-browser-rpc-and-binary-arguments).

## Earlier setup verification and initial deployment attempt

The user confirmed successful iPhone setup on MiniPC after the corrected identity binary was installed and the MApp was published as version `170`, preserving the application MID. Leither was not restarted. This verifies the reported enrollment outcome, not every multi-user, transfer, or revocation scenario.

The later browser QR, sharing, direct-discovery, and UI changes are source implementations. Go builds, the web production build, and iOS simulator compilation passed during this work; the final invitation-label rename was a text-only edit. No automated tests were run. New QR pairing and the share sheet have not been verified interactively.

The attempted MiniPC activation of these later changes stalled while the publishing helper resolved the application, before upload. That helper was stopped, and the backed-up installed application files and identity binary were restored. Running services were not restarted. At that point the new QR API and browser UI were not live on MiniPC. The successful `0.7.21` deployment below supersedes that initial outcome. Identity-service health responded during diagnostics while interpreted app health timed out; the underlying delay remains unresolved and was not established to be caused by gateway routing.

The immutable npm `0.7.20` baseline does not include the later session fixes. No new npm version had been published at that stage; `0.7.21` was published in the subsequent deployment. Displayed `0.7.20` metadata alone cannot establish whether a node has the locally installed fixes.

## Deployment follow-up: 0.7.21

The later deployment request successfully published the QR/sharing MApp as version `172` under the same application identity. Explicit-version health reports `0.7.21`; the published browser bundle and release manifest match the local release build. The `last` interpreted response initially remained cached at `0.7.20`, while static assets already served the update. Leither was not restarted.

The matching Linux identity binary is installed on MiniPC, with the previous files retained in a deployment backup. Its service restarted at 20:31 CST, and the new `household_info` endpoint returned `browser_pairing: 1`. The cached `last` health response subsequently advanced to `0.7.21` without restarting Leither. The signed updated iOS app was installed on the connected iPhone without uninstalling it. The browser QR screen loaded successfully through MiniPC’s LAN address. The public-IP browser attempt was refused from this computer, so off-LAN browser access is not verified. End-to-end phone approval and invitation sharing still require interactive acceptance.

## User test handoff

The user confirmed completion of the identity-service restart and will now run the interactive checks. Deployment is complete; test results have not yet been reported. No additional setup invitation or node upgrade is needed for this round.

| Check | Expected behavior | Status |
|---|---|---|
| Pair a browser | On iPhone, open **Settings → My devices → Pair a browser**. Copy/share the URL, open it on a computer, scan its QR in LifeDrive, and approve. The browser opens the same personal drive and appears in My devices. Use the same network when the phone supplies a LAN URL. | QR rendering verified; phone approval pending user test |
| Pair another device | The action displays progress, then immediately opens the system share sheet. Share via AirDrop or a compatible messaging app; saving to Files is optional. Import on the other device and approve its matching code on the existing manager. | Pending user test |
| Cancel invitation creation | Cancel returns control to the screen without leaving a greyed-out view or an empty share sheet. | Pending user test |
| Invite another user | The administrator shares an invitation; the recipient creates a separate user and private drive. | Pending user test |

Record results only after they are reported or observed. Do not treat the completed service restart as confirmation that browser approval or invitation sharing passed.

## Remaining work

- Verify browser QR approval, immediate sharing/cancellation, another device joining the same drive, separate users' file isolation, and revocation during transfers on the updated installation.
- Repair the private repository’s `LIFEDRIVE_RELEASE_TOKEN` to restore automated synchronization. The `0.7.21` release used the documented public-repository fallback and successful npm OIDC publishing. MApp updates follow the existing application MID through Leither; npm upgrades remain necessary for installer and compiled service changes. Mobile app installation is separate.
- Implement the selected node-operator account-repair command.
- Implement iOS/Android photo and file sync, background queues, source identities, and commit reconciliation. WeChat, LINE, Messenger, and other source adapters remain planned; no sync engine or social-app integration was delivered in this session.

Architecture and future requirements remain in [multiple users and mobile-led setup](LIFEDRIVE_HOUSEHOLD_USERS.md). Detailed service behavior and limitations are in the [identity-service README](../apps/lifedrive-identity/README.md).

## Completed release verification

- Source commit: `854299937bbf4de8dde0d6f2abb70cb4c47e4bbc`; immutable annotated tag: `lifedrive-v0.7.21`. The source commit was pushed to `main` before the tag.
- Public installer commit: `603ae34`; [public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.21) is published, not a draft or prerelease, with exactly the installer, archive, and checksum assets.
- npm verified `version=0.7.21`, `latest=0.7.21`, and a non-empty integrity value. Public trusted-publishing run `34227988879` succeeded.
- Archive SHA-256: `8c582989178de4f072bf859cc7bd0c51a5e064c889ef93c8d6585b0d3f1571f8`. Contents were checked against the allowlist and the checksum verified.
- Private run `34226679313` built successfully but failed synchronization because `GH_TOKEN` was empty; `LIFEDRIVE_RELEASE_TOKEN` remains unconfigured. No npm publication was performed from the developer machine.

Pinned installer command for other existing installations, run on their Leither node:

```bash
npx --yes @inoku/lifedrive@0.7.21 --upgrade
```

MiniPC’s application and running identity service are already updated. The installer command is not needed to repeat this completed deployment. No automated test suites were run.
