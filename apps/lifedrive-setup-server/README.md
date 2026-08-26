# LifeDriveSetupServer

LifeDriveSetupServer is the phone-friendly, local-network onboarding surface for a new LifeDrive device. It uses only Node.js built-in modules and invokes the existing publication and owner scripts instead of duplicating Leither authority in a web process.

The device listens on its LAN address (normally advertised as `http://lifedrive.local:8010/`). The included Avahi service advertises the setup page; an appliance image should set its hostname to `lifedrive` and copy that service definition into `/etc/avahi/services/`. The numeric private IP and port remain a fallback. A one-time code printed on the device label or installer console claims the setup session. The page then:

1. publishes the `lifeDrive` application and records the resulting application MID;
2. creates the native node-local owner and grants that UID rights on the deterministic drive;
3. sends only the chosen public username, published app MID, and enrollment code to the AV1 registry service;
4. redirects to `https://<username>.inoku.uk/` after AV1 binds the domain.

The password, browser setup session, host key, and owner UID never leave the household node. The password is passed to `lifeDrive-owner.sh` only in the child process environment and is never written to setup state or logs.

The physically owned node does not enforce a LifeDrive-specific password length. The setup page accepts the owner's choice, including an empty value, and leaves any native credential constraint to the installed Leither runtime.

Setup state is persisted after every completed step in `/home/pi/demo/lifeDrive.setup.json`. Publication also writes `lifeDrive.appid`, while owner setup writes `lifeDrive.owner` and `lifeDrive.drivemid`. The stream receiver reads those runtime IDs automatically. A power loss therefore resumes from the last durable boundary instead of republishing the app or creating another owner. If AV1 or the internet is unavailable, local owner setup remains complete and only public-address registration is retried.

Required deployment values:

```text
LIFEDRIVE_REGISTRY_URL=https://<av1-registry-host>/v1/usernames/register
```

An appliance may preload `LIFEDRIVE_REGISTRATION_CODE`; otherwise the setup page asks the user for the enrollment code supplied by Inoku. The default listener is `0.0.0.0:8010`. Production appliance firewall rules should expose that port only on the private LAN.

On first start, the service creates `/home/pi/demo/lifeDrive.setup-code` with mode `0600` and prints that persistent code when the service starts. Appliance provisioning should copy it onto a physical label or QR code. The code is removed when public setup completes. Reopening a completed setup requires an explicit physical recovery procedure; the web endpoint cannot unlock itself.
