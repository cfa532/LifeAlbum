# LePan 0.7.74 deployment — October 18, 2026

Source commit c342be865666a963d7504dc29caddfbb6e0ca995 and annotated tag
lifedrive-v0.7.74 are pushed. Private workflow 39090929546 and public npm workflow
39091206524 succeeded. The public GitHub release has all six expected assets and
is neither draft nor prerelease. Public installer tag commit is
9a39026a1fa90b7d7740292cb6db37be00a76149.

The published bundle SHA256 is
5a4a68d55e18d0fc45f2f6f04cb6b7216f68938a93cf9c405be5b6a5420f4e5f.
The archive checksum, complete allowlisted listing and launcher source were
verified before using the immutable GitHub fallback during npm propagation.

MiniPC and gen8 upgrades both exited zero and confirmed 0.7.74 active with users
and device keys preserved. Both report is_provider=true for the shared app and
have active identity services. Both installed identity binaries match release
SHA256 1fce2f6dc095df6b58a41ceedd5fedd1d9aab7b0745ae360ec132e746afc3129.

gen8 and public HTTP drive.lepan.org serve identical web bundle SHA256
f6398501d980b469289a83998da232d9ae82d4a11313e5366045bda27951ab64;
both active release manifests report 0.7.74. No Leither restart, forced sync or
app-version deletion was needed. The previous gen8 version mismatch resolved.

No tests were run. Backend/service/web production compilation, shell syntax,
static diff checks and runtime deployment checks passed. The matching store version metadata and store-upload record are included in the
subsequent documentation commit. No tests were run.

Actual isolated-cache npm pack succeeded; npm latest is 0.7.74. Tarball integrity, launcher source, and release archive matched. Integrity: sha512-ifQ2nBRspa+rnldy2/ECKVIlLeIOlcUvQEQdHbnUzbz228ypMzebnxEtVnGyGA6Qo7HslvU+145JDlwCRrnwlA==

## Upgrade and release links

```bash
npx --yes @inoku/lepan@0.7.74 --upgrade
```

Run on the server hosting Leither. npm latest points to 0.7.74.

- [Public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.74)
- [Source workflow](https://github.com/cfa532/LifeAlbum/actions/runs/39090929546)
- [npm workflow](https://github.com/cfa532/lifedrive-installer/actions/runs/39091206524)

## Earlier 0.7.73 deployment

Source 6f5f355 and release lifedrive-v0.7.73 were published successfully before
0.7.74. MiniPC and the public web endpoint served 0.7.73; gen8 installed its files
but still served 0.7.64. Its local last pointer was 308, while the network advertised
236; reading those versions returned 0.7.64 and 0.7.73 respectively. The installer
reported successful sync but failed activation. That observation did not establish
that metadata deletion or forced sync was needed. After the owner clarified the
provide/publish requirements and completed gen8 publication, 0.7.74 added provider
registration and both node upgrades succeeded. No stale versions were deleted.
