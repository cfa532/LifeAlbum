# LifeDrive implementation record — 2026-09-08

This records the session's implemented changes and deployment status. The initial documentation handoff was left uncommitted as requested; the subsequent deployment request prepares these changes for release `0.7.21`. MiniPC is the deployment target until instructed otherwise.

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
| Direct node discovery | iOS no longer looks up or falls back through `gw.inoku.uk`. It discards old gateway cache entries, resolves addresses through Leither public HTTP APIs, and verifies candidates with `GetVar("", "hostid")`. Concurrent lookups share work and use bounded requests. |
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
- Confirmed public client and identity-service upstream calls use Hprose HTTP `/webapi/`. The exported `lapi.InitStubByUrl` helper is used only on the fixed local MApp-to-identity WebSocket connection. It is not the public HTTP client path. See [Leither API notes](LEITHER_AND_MIMEI.md#94-browser-rpc-and-binary-arguments).

## Verified and deployed scope

The user confirmed successful iPhone setup on MiniPC after the corrected identity binary was installed and the MApp was published as version `170`, preserving the application MID. Leither was not restarted. This verifies the reported enrollment outcome, not every multi-user, transfer, or revocation scenario.

The later browser QR, sharing, direct-discovery, and UI changes are source implementations. Go builds, the web production build, and iOS simulator compilation passed during this work; the final invitation-label rename was a text-only edit. No automated tests were run. New QR pairing and the share sheet have not been verified interactively.

The attempted MiniPC activation of these later changes stalled while the publishing helper resolved the application, before upload. That helper was stopped, and the backed-up installed application files and identity binary were restored. Running services were not restarted. The new QR API and browser UI are therefore **not live on MiniPC**. Identity-service health responded during diagnostics while interpreted app health timed out; the underlying delay remains unresolved and was not established to be caused by gateway routing.

The immutable npm `0.7.20` baseline does not include the later session fixes. No new npm version was published. Displayed `0.7.20` metadata alone cannot establish whether a node has the locally installed fixes.

## Deployment follow-up: 0.7.21

The later deployment request successfully published the QR/sharing MApp as version `172` under the same application identity. Explicit-version health reports `0.7.21`; the published browser bundle and release manifest match the local release build. The `last` interpreted response initially remained cached at `0.7.20`, while static assets already served the update. Leither was not restarted.

The matching Linux identity binary is installed on MiniPC, with the previous files retained in a deployment backup. Loading it requires the operator to run `sudo systemctl restart lifedrive-identity.service`; MiniPC does not permit that operation without the local sudo password. The signed updated iOS app was successfully installed on the connected iPhone without uninstalling it. End-to-end QR approval and sharing still require interactive acceptance. npm publication is tracked separately from these node/app installation steps.

## Remaining work

- Complete the identity-service restart on MiniPC and confirm the cached `last` app response advances. The matching MApp and iOS app have now been installed; Leither does not need restarting.
- Verify browser QR approval, immediate sharing/cancellation, another device joining the same drive, separate users' file isolation, and revocation during transfers on the updated installation.
- Publish a new immutable npm installer release when requested. MApp updates follow the existing application MID through Leither; npm upgrades remain necessary for installer and compiled service changes. Mobile app installation is separate.
- Implement the selected node-operator account-repair command.
- Implement iOS/Android photo and file sync, background queues, source identities, and commit reconciliation. WeChat, LINE, Messenger, and other source adapters remain planned; no sync engine or social-app integration was delivered in this session.

Architecture and future requirements remain in [multiple users and mobile-led setup](LIFEDRIVE_HOUSEHOLD_USERS.md). Detailed service behavior and limitations are in the [identity-service README](../apps/lifedrive-identity/README.md).
