# Sync archive discovery checks

Run only when tests are requested. The executable uses the production models
with in-memory directory listings and never connects to a node. This supplements
interactive navigation checks; it is not an end-to-end sync or authorization test.

From the repository root, with a simulator already booted:

```sh
LIFEDRIVE_CHECK_WORK=$(mktemp -d /private/tmp/lifedrive-archive-checks.XXXXXX)
LIFEDRIVE_CHECK_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
LIFEDRIVE_CHECK_ARCH=$(uname -m)
xcrun --sdk iphonesimulator swiftc \
  -sdk "$LIFEDRIVE_CHECK_SDK" \
  -target "$LIFEDRIVE_CHECK_ARCH-apple-ios18.0-simulator" \
  -module-cache-path "$LIFEDRIVE_CHECK_WORK/module-cache" \
  apps/lifedrive-ios/LifeDrive/Core/Hprose.swift \
  apps/lifedrive-ios/LifeDrive/Models/DriveModels.swift \
  apps/lifedrive-ios/LifeDrive/Core/SyncSource.swift \
  apps/lifedrive-ios/Shared/DriveAreas.swift \
  apps/lifedrive-ios/LifeDrive/Models/SyncArchives.swift \
  apps/lifedrive-ios/Tests/SyncArchivesChecks.swift \
  -o "$LIFEDRIVE_CHECK_WORK/checks"
xcrun simctl spawn booted "$LIFEDRIVE_CHECK_WORK/checks"
```

If several simulators are booted, replace `booted` with the target device UUID.
Success prints `All 7 sync archive checks passed.` and exits with status 0.
A failed assertion exits unsuccessfully and identifies the unmet condition.
