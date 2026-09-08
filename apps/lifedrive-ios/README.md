# LifeDrive for iOS

The phone client, and the sibling of `apps/inoku-web-demo`. It browses and manages
the user's drive, keeps its independent device key in Keychain, and approves
browser pairing by scanning a QR code. Household browsers use their own temporary
keys and HTTP-compatible signing libraries; they do not receive the phone's key.
Public sharing and anonymous delivery remain legacy-mode features and are not
enabled through the household service.

See [browser pairing](../../docs/LIFEDRIVE_QR_LOGIN.md) and the
[2026-09-08 implementation record](../../docs/LIFEDRIVE_SESSION_2026-09-08.md)
for current behavior and deployment status.

## Building

```bash
xcodebuild -project apps/lifedrive-ios/LifeDrive.xcodeproj -scheme LifeDrive \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

No package manager and no dependencies. The Xcode project uses a synchronized
file-system group, so a new file under `LifeDrive/` joins the target by existing;
`Info.plist` is the one membership exception.

## Why there is no hprose pod

The sibling Tweet app uses the `hprose` CocoaPod. This one does not.

LifeDrive needs a very small part of that library: one `RunMApp` call shape plus
`LoginWithPPT`, `GetVar` and `Logout`. The pod is an Objective-C library built
around a blocking API and deprecated SSL calls, and wrapping it to hide its
threading model is more code than the format itself. `Core/Hprose.swift`
implements hprose 2.0 serialization directly, taken from the reference
implementation this project already ships in the browser (`hprose-html5`,
`src/Writer.js` and `src/Reader.js`), so the two clients agree by construction.

It was verified against live nodes rather than only against itself: a `health`
call encoded by this writer is parsed by Leither, and the reply -- nested maps,
back-references, integers, booleans -- is decoded by this reader.

## How the phone reaches the node

The reverse of the web client's order. A phone has no mixed-content rule and no
secure-origin requirement, so the client resolves and uses direct addresses without a gateway fallback:

1. resolve the node ID through published Leither entry pages and public HTTP `GetVar("", "ips", nodeID)`;
2. race the advertised `host:port` candidates with `GetVar("", "hostid")`, because an
   unreachable address costs a full connect timeout and a node may advertise
   several;
3. keep the working direct address. After a household transport failure, probe
   the public node identity before discarding the route: a reachable node with
   an unresponsive LifeDrive app gets a distinct error. Cancellation and
   application refusals do not discard the route.

`NSAllowsLocalNetworking` is set for the same reason: a household node speaks
plain HTTP and has no certificate for an address that moves.

## Layout

```text
LifeDrive/
  Core/       Hprose codec, HTTP client, node resolution, session,
              device identity and Keychain, QR envelope, the drive API
  Models/     what the entries return
  Screens/    SwiftUI: pairing, files, waiting, sharing, scan, settings
```

`AppModel` is the one `@MainActor` observable; every network call goes through
`DriveClient`, which is an actor. Values cross that boundary, not models.

## Household device management

**Pair a browser** provides a copyable/shareable node-hosted HTTP URL and a scanner for household browser QR requests. **Pair another device** immediately presents the invitation attachment in the system share sheet; AirDrop, compatible messaging apps, and Save to Files are choices. Invitation creation shows progress with cancellation, and the share sheet is driven by the actual attachment to avoid an empty first presentation. **Invite another user** creates a separate user and private drive on the node, with no same-household requirement. The account list is **People on this node**. Recovery export and secret entry have been removed; recovery assistance is directed to the node operator.

The household QR flow requires the matching updated identity service and MApp. It grants the browser an independent, expiring, revocable device identity rather than a phone passport. The signed updated app has now been installed on the connected iPhone, and MiniPC publication subsequently succeeded as MApp version `172`. The matching identity service is now running, and the browser QR screen loads through MiniPC’s LAN address. Phone approval and sharing remain to be confirmed interactively.
