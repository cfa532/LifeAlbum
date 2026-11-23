# LePan 0.7.98 — safe upgrade publication

## Source and fixes

- Source commit: `681afd9e6635b4f64163691f654a8de32ecc52c7`.
- Annotated source tag: `lifedrive-v0.7.98`.
- Both were pushed to `cfa532/LifeAlbum` on November 23, 2026.
- User documentation now describes the pinned command, readiness check, and
  automatic account-service restart instead of asking ordinary users to finish
  application publication or restart services manually.

The incident exposed two separate release states: npm 0.7.97 had been published,
but the shared application still served 0.7.96. The old upgrade replaced files
before detecting the missing shared-app activation.

The 0.7.98 release changes that order:

1. The private workflow stages the tagged installer payload privately.
2. The maintainer activates that audited shared application on the retained
   publisher and verifies its explicit version and `last`.
3. The private public-distribution gate and public npm gate both require the
   manifest, running backend and web bundle to match the staged release.
4. Unix and Windows installers synchronize and check readiness before replacing
   installed app files or stopping the account service.
5. The web notice compares newer versions and pins the offered command. Its
   installed-version label prefers the paired node's locally installed release.

Household upgrades only synchronize, including on a node that holds publishing
authority. They do not publish a bundled manifest over a newer direct-Android
update. Users, device keys, files and backups remain in their existing state.

## Workflow and shared-app verification

- [Private workflow](https://github.com/cfa532/LifeAlbum/actions/runs/45110061926):
  attempt 1 built the payload and all native packages, then stopped at the new
  activation gate while the shared app still reported 0.7.97. Public distribution
  had not started. After activation, attempt 2 succeeded.
- minipc's running Leither directory was discovered as `/mnt/tweet/tweet` and its
  node identity verified before mutation. Only the audited `lifeDrive/` payload
  was published through its retained publisher script.
- Local and advertised network `last` advanced from **581** to **583**.
  Explicit version **583** and `last` report server **0.7.98**; their web SHA-256
  matches the staged release. The public `drive.lepan.org` routes also match.
- Prior application files remain in
  `/mnt/tweet/tweet/deploy-backups/lifedrive-publisher-0.7.98.oexe1kw0/`.
- Android **0.1.39 (42)** metadata was preserved. No APK or store submission
  accompanied this server release.
- [Public trusted npm workflow](https://github.com/cfa532/lifedrive-installer/actions/runs/45114469316):
  success. Its log confirms the active matching shared app before npm accepted
  `@inoku/lepan@0.7.98`.
- [Public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.98):
  final, neither draft nor prerelease, with all six required assets. Its bootstrap,
  bundle and checksum match the audited private staging payload.

| Artifact | SHA-256 |
|---|---|
| Downloaded npm tarball | `9fee802882d068efd1aa00e113ce2a5af0f830e22e4392364e2d7c751aa1fb67` |
| Release bundle | `a947035568c80ca1b73b82f5efa8a090f5e19ab610123ddecb7044c2d66f1b56` |
| Served web bundle | `5651b73d2b5bf55f53a5705fbdc263894978b4977c3ba9871437e0e3a6529d5a` |
| Linux amd64 identity binary | `384ed1c0a35ff42a6ef05ceb2ef523ea867059d0c789301dbf5cac8ac5d2a506` |

The complete archive contains 74 allowlisted files, including 25 tagged app
source/script files. There are no links, publisher helper, node configuration,
private credentials, hosted-demo assets or Apple metadata.

## Final registry and node verification

Registry metadata exposes **0.7.98** and sets `latest` to it. The actual
`npm pack @inoku/lepan@0.7.98` download completed from an isolated cache. Its
eight-file payload, launcher, manual, installers and bundled archive match the
tagged source and audited release. SHA-512 integrity matches the registry:

```text
sha512-b5n2Ya+/4hosCb4EXEa1rvWweEGnpAdOSRp04eJp29GrH/7b0AUr1zs/2wTdSVR3JuK1Gn2IGOZemE11nGKDng==
```

npm accepted publication before its metadata and tarball endpoints propagated.
Both initially returned HTTP 404; the release was kept immutable and verification
continued until the ordinary package download succeeded. Publication was not
repeated.

Minipc's ordinary `npx --yes @inoku/lepan@0.7.98 --upgrade` completed with exit
**0** and the active-version confirmation. Its private output confirms that
readiness passed **before** the previous-files backup and file replacement.
The identity service is active; both its installed binary and running executable
match the release's Linux amd64 SHA-256 above. Explicit app version **583** and
`last` still match the release, and the node advertises the shared app. The
household upgrade did not republish or advance `last`, despite the retained
publishing authority on this node. Raw successful upgrade output was shredded.

Gen8's ordinary pinned command downloaded and prepared the package, but its
preflight synchronization remained blocked while a pre-existing `Leither repo gc`
operation was running. At inspection, that unrelated operation had already run
for over an hour. An explicit pull from the advertised public provider also
waited. Only the release-owned sync children were stopped; GC and the Leither
service were left untouched. The cancelled preflight confirmed that installed
files and the running account service were left unchanged. Final checks verified
that gen8 remains on **0.7.97** with its existing identity service active and its
installed/running binary matching the verified 0.7.97 build. Release-owned raw
logs were shredded, and unrelated maintenance output was preserved.

**Remaining operation:** after gen8's existing garbage collection completes,
rerun the same pinned command there. The public 0.7.98 installer release is
complete; gen8's node upgrade is deferred rather than reported as successful.

```bash
npx --yes @inoku/lepan@0.7.98 --upgrade
```

Local verification workspace:
`/private/tmp/lifedrive-release-0.7.98.OyXanb/`.

## Validation

The Go build, Vue production build, JavaScript and shell syntax checks, YAML
parsing and whitespace checks passed. No tests ran. Full TypeScript checking
remains affected by existing dependency declarations, Vue module declarations,
and an unrelated `networkDrives.ts` typing error. Windows and macOS packages
were built in CI; their runtime installation has not been exercised here.

Successful raw publisher output was kept private and shredded. Leither was not
restarted and no public listener was added.
