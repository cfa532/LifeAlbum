# LifeDriveStreamServer

LifeDriveStreamServer is the private-LAN byte-transfer companion to the Leither-hosted LifeDrive MApp. It uses only Node.js built-in modules.

The browser sends each file as one streamed HTTP `PUT`. The receiver writes the request body to a temporary file on gen8, invokes the local Leither CLI to add that file to IPFS, references the CID at the requested path under `/appDrive`, flushes the tree, and commits the resulting root CID to the existing File MiMei. File bytes therefore cross the LAN once and do not pass through repeated Hprose `RunMApp` calls.

The receiver resolves its runtime IDs from setup state by default:

- `/home/pi/demo/lifeDrive.drivemid`: the deterministic `lifeDrive` File-MiMei ID saved by owner setup.
- `/home/pi/demo/lifeDrive.appid`: the published LifeDrive application MID saved by publication.

`LIFEDRIVE_DRIVE_MID` and `LIFEDRIVE_APP_ID` may override those files. `LIFEDRIVE_KEY_FILE` may select a separate node-owner key, but the default uses the local node identity from its protected Leither work directory. A key filename is never fixed and the key file must not be placed in this repository.

Optional variables configure the listener and Leither binary. The safe default listener is `127.0.0.1:8011`; a LAN deployment binds only the server's private interface. The service can start before onboarding: it restarts until the publication and drive state files exist, then becomes ready without asking the user to edit an environment file.

The browser sends its expiring native SID in `X-LifeDrive-Sid`. Before accepting bytes, the receiver runs the published `access_check` entry and requires native modify access to the drive. Publication remains separate from the local File-MiMei commit.
