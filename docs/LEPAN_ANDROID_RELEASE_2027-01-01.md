# LePan Android release — January 1, 2027

**0.1.46 (versionCode 49)** for all three flavors, built from `3cae96f9` (main).

- Fixes the Files screen showing through MPG and WMV videos on some phones
  (Pixel 10a): libVLC draws frames with zero alpha there, and its opaque
  TextureView copied that alpha into the see-through viewer window. The
  comparison with and without the fix was made on a Pixel 10a in a small test
  app, not in LePan itself.
- Adds Details to the file menus (type, size, modified date, location).

The owner signed every file. Files are in `/private/tmp/lepan-android-0.1.46-49/`.

## Direct APK — published

- `LePan-direct-0.1.46-49.apk`, 67,906,254 bytes, SHA-256
  `e974f2cb5f6f87b2782f564e6c47a87c00c1a8527fd5a9454a9882964eb6137c`,
  debug certificate `94d9a7dc…268901`, 16 KB alignment checked.
- CID `QmUsSLTXCzM7KTmiZoZgs2PxwjGuH3237nqkvE7jcaoX6L`, package MiMei
  `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- Published from minipc (`/mnt/tweet/tweet`); the app's `last` is **659**. The
  server version stays 0.7.105, and no service was restarted. Previous APK and
  manifest: `deploy-backups/android-49-20270101.lwnZlK/`.
- The update feed advertises 49 / 0.1.46. Downloads from minipc, from its
  public address `125.229.161.122:8088` and from
  `https://lepan.org/download/LePan.apk` all match the signed file.
- Not installed on a phone before publishing, by the owner's choice.

## Google Play — signed, not submitted in this record

`LePan-0.1.46-49.aab`, 35,871,870 bytes, SHA-256
`401f2561a2244f5a84f7b74d22114cff181d445ced6042ec304a28ab36da894a`, upload
certificate `42:B9:90:AF…37:39`. The owner approved the release notes
(`release-notes-0.1.46.txt`) and uploads the bundle.

## 应用宝 — signed, not submitted

`LePan-china-0.1.46-49.apk`, 67,893,960 bytes, SHA-256
`7cb9c1bdfde4c3565d9dea5f43b4a45c0b1302a92e5831f3a28a92ac78f45762`,
certificate `460c8d3d…5844`.

No tests were run.
