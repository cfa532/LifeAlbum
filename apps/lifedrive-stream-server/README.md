# LifeDriveStreamServer

LifeDriveStreamServer is the private-LAN byte-transfer companion to the Leither-hosted LifeDrive MApp. It uses only Node.js built-in modules.

The browser sends each file as one streamed HTTP `PUT`. The receiver writes the request body to a temporary file on the authoritative Leither node, invokes the local Leither CLI to add that file to IPFS, references the CID at the requested path under `/appDrive`, flushes the tree, and commits the resulting root CID to the existing File MiMei. File bytes therefore cross the LAN once and do not pass through repeated Hprose `RunMApp` calls.

The receiver resolves its runtime IDs from SSH installation state by default. For a Leither root at `/home/pi/demo`, the files are:

- `/home/pi/demo/lifeDrive.drivemid`: the deterministic `lifeDrive` File-MiMei ID saved by owner setup.
- `/home/pi/demo/lifeDrive.appid`: the published LifeDrive application MID saved by publication.

`LIFEDRIVE_DRIVE_MID` and `LIFEDRIVE_APP_ID` may override those files. `LIFEDRIVE_KEY_FILE` may select a separate node-owner key, but the default uses the local node identity from its protected Leither work directory. A key filename is never fixed and the key file must not be placed in this repository.

Optional variables configure the listener and Leither binary. Running `server.js` directly defaults to `127.0.0.1:8011`; the SSH installer binds `0.0.0.0:8011` so browsers on the household LAN can upload, and instructs the operator to restrict that port with the node firewall. A more specific private-interface address can be supplied with `--stream-host`.

`lifeDrive-install-service.sh` creates a systemd user unit on Linux or a LaunchAgent on macOS with paths derived from the selected Leither root. The SSH installer starts this persistent service only after app publication and owner-drive creation have written the required runtime IDs.

The browser sends its expiring native SID in `X-LifeDrive-Sid`. Before accepting bytes, the receiver runs the published `access_check` entry and requires native modify access to the drive. Publication remains separate from the local File-MiMei commit.
