# LifeDriveStreamServer

LifeDriveStreamServer is the private-LAN byte-transfer companion to the Leither-hosted LifeDrive MApp. It uses only Node.js built-in modules.

The browser sends each file as one streamed HTTP `PUT`. The receiver writes the request body to a temporary file on gen8, invokes the local Leither CLI to add that file to IPFS, references the CID at the requested path under `/appDrive`, flushes the tree, and commits the resulting root CID to the existing File MiMei. File bytes therefore cross the LAN once and do not pass through repeated Hprose `RunMApp` calls.

Required environment variables:

- `LIFEDRIVE_KEY_FILE`: path to the node owner's key file. The filename is not fixed and the key file must not be placed in this repository.
- `LIFEDRIVE_DRIVE_MID`: the deterministic `lifeDrive` File-MiMei ID returned by `drive_open`.

Optional variables configure the listener, Leither binary and compatibility grant. The safe default listener is `127.0.0.1:8011`; the gen8 deployment explicitly binds `192.168.99.1:8011` so only its private LAN interface accepts uploads.

The streamed receiver is intentionally private-development infrastructure. The compatibility grant is not production authentication, the endpoint must remain limited to the trusted LAN, and publication remains separate from the local File-MiMei commit.
