# LePan 0.7.76 deployment — October 19, 2026

This record covers installer publication, shared-app activation, and the verified
minipc/gen8 upgrades. Follow the [npm release runbook](LIFEDRIVE_NPM_INSTALLER_RELEASE.md)
and [node deployment procedure](LEPAN_AFTER_RELEASE_RUNBOOK.md#1-upgrading-nodes)
for the repeatable steps.

## Release and source

- Source commit: `fb20ccebd62fccbe115c1fd06039fda0d758eaba`.
- Annotated source tag: `lifedrive-v0.7.76`, pushed after the release commit reached `main`.
- [Private build/publish workflow](https://github.com/cfa532/LifeAlbum/actions/runs/39182710106): success.
- [Public trusted npm workflow](https://github.com/cfa532/lifedrive-installer/actions/runs/39183130190): success.
- [Public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.76): final, neither draft nor prerelease, with all six expected assets.
- npm: `@inoku/lepan@0.7.76`; `latest` points to `0.7.76` at verification.

The release includes Copy/Paste across Files, Synced and network sources,
node-side network-file ingestion through the existing IPFS/catalog path, and
the separately committed avatar-retention fix. It excludes the newer
uncommitted network-share work that appeared in the shared checkout while CI
was running. That work was preserved. Verification used a separate snapshot of
the immutable source tag and a fresh build of its web assets.

## Package verification

The actual npm download succeeded from an isolated cache. Its SHA-512 integrity
matched registry metadata:

```text
sha512-HRQ1PEw5oeSvg6sLVuFXflXfKZ7d8RemcDFBrxNcGlVxECiMVA6y4g9gKJ/HXlWPR2n8lQIM37sMNnseyh3gzg==
```

| Verified artifact | SHA-256 |
|---|---|
| Downloaded npm tarball | `9c6cc0d2a47f579db414feb86ef1a80035b6959e43cfb758486feaf61190f2c4` |
| `lifedrive-bundle.tar.gz` | `164ca62b0c81e02bf07c239e3e528a2e56f4543fcfb550ecfdb7543d16306512` |
| Served `lifedrive.js` | `93da0042b46c625a63cd96825a56e0fce0f53b8e522bb79386b53923cd3d43a4` |
| Linux amd64 identity binary | `aad1cc94c57e56d2832940c13705beeb4e1ee48713f29c98a03aace4ae454d5a` |

The npm payload had exactly the expected eight files. Launcher and installers
matched tagged source; the bundled archive checksum matched its sidecar and
public GitHub asset digest. The archive contained exactly 57 allowlisted files,
with no links, credentials, publisher script, hosted-demo directory, Apple
metadata, or extra files. Every application source/script/web file matched the
tagged source or its independently rebuilt web output.

## Shared application and node activation

The audited release's `lifeDrive/` contents were transferred to minipc after
backing up its existing application directory. The retained publisher script
completed upload, backup and publication for the unchanged shared App MID
`FKI2uZtAp6ZjUeecxQ4PvBq4bvK`. The resulting committed application version was
**324**; local and advertised network `last` agreed.

minipc's pinned installer exited zero and reported 0.7.76 active with users and
device keys preserved. gen8's initial npm attempt stalled before launching the
installer, with a registry timeout. The same audited npm tarball was transferred
over SSH and its SHA-256 rechecked on gen8. Only the identified stalled download
process was stopped. The package's own launcher ran with the same `--upgrade`
and `--leither-root /mnt/2T3/demo` arguments, using its matching cached `qrcode`
1.5.4 dependencies. This offline attempt exited **0** and reported 0.7.76 active
with users and device keys preserved. The cancelled online attempt was not
counted as a successful upgrade.

Final verification on **both minipc and gen8** established:

- Explicit application version `324` and `last` manifests report 0.7.76.
- Explicit-version and `last` backend health report 0.7.76 and successful loading.
- Served web checksums match the release; the public `drive.lepan.org` direct
  MiMei route serves the same manifest and web checksum.
- The identity service is active and healthy; both its installed binary and
  running executable match the release's Linux amd64 binary.
- Both nodes advertise the shared application as providers.

Only the identity services were restarted. Leither was not restarted. Raw
publisher and upgrade logs were private, only allowlisted status lines were
displayed, and those raw logs were shredded afterward. No keys, identities, or
node configuration were copied into the release.

No tests were run. Production compilation, static checks, archive verification,
and deployment-readiness checks passed. This record does not claim network
copy/import behavior was exercised against real user files.

## Pinned upgrade command

Run on the server hosting Leither:

```bash
npx --yes @inoku/lepan@0.7.76 --upgrade
```

minipc and gen8 are already upgraded. There is no outstanding activation or
workflow-secret repair for this release. gen8's registry connection caused the
online download failure; the identical verified offline package completed its
upgrade.


## Follow-up: gen8 offline npx cache recovery

A later retry of the regular online 0.7.76 command stalled in npm package
preparation before the installer started. gen8 already served 0.7.76 with a
healthy identity service. The previously verified npm tarball's SHA-256 was
checked again, then `npm cache add <verified-tarball> --offline --audit=false
--fund=false` seeded npm's own cache. Running `npx --offline --yes
@inoku/lepan@0.7.76 --upgrade` with audit/fund disabled completed with exit **0**
and reported 0.7.76 active, preserving users and device keys. Raw output was
private and shredded. This validated the simpler cache-based workaround in the
node runbook; it did not create a different package or release version.
