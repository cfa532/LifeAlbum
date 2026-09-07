# LifeDrive for iOS

The phone client, and the sibling of `apps/inoku-web-demo`. It does what the web
client does -- browse, read, write, share, publish upload links, and confirm what
anonymous senders delivered -- and two things the web client cannot:

- **it holds the identity.** The device key lives in the Keychain, which is where
  a private key belongs. In a browser the same key is an IndexedDB `CryptoKey`,
  which is the best a page can manage and is what forces the page onto HTTPS.
- **it signs a browser in by scanning.** See `docs/LIFEDRIVE_QR_LOGIN.md`.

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
secure-origin requirement, so the direct address is the goal and the gateway is
the fallback:

1. resolve the node id through the gateway's `node_ips`;
2. race the advertised `host:port` candidates with a `health` call, because an
   unreachable address costs a full connect timeout and a node may advertise
   several;
3. keep whichever answers, and drop it the moment a request fails at the
   transport -- a home connection's address changes, and re-resolving is the only
   thing that recovers from that.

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
