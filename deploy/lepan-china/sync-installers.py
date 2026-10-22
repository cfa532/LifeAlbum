#!/usr/bin/env python3
"""Mirror an official public GitHub release, verifying every asset before activation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import tempfile
import urllib.request

base = Path('/var/www/lepan.org.cn/downloads')
base.mkdir(parents=True, exist_ok=True)
parser = argparse.ArgumentParser()
parser.add_argument('--metadata', type=Path, help='Official gh release view JSON, transferred by the operator')
parser.add_argument('--download-base', help='Alternative official asset origin; every byte is still verified against GitHub digests')
args = parser.parse_args()
if args.metadata:
    raw = json.loads(args.metadata.read_text())
    release = {'tag_name': raw['tagName'], 'draft': raw.get('isDraft', False), 'prerelease': raw.get('isPrerelease', False), 'html_url': raw['url'], 'assets': [{**a, 'browser_download_url': a['url']} for a in raw['assets']]}
else:
    request = urllib.request.Request('https://api.github.com/repos/cfa532/lifedrive-installer/releases/latest', headers={'User-Agent': 'LePan-Shanghai-Mirror', 'Accept': 'application/vnd.github+json'})
    with urllib.request.urlopen(request, timeout=60) as response:
        release = json.load(response)
tag = release['tag_name']
if release['draft'] or release['prerelease'] or not tag.startswith('lifedrive-v') or any(c not in '0123456789.' for c in tag[len('lifedrive-v'):]):
    raise SystemExit('Refusing an unexpected release')
names = ('LePan-Setup-windows-x64.exe', 'LePan-Setup-macos-arm64.pkg', 'LePan-Setup-macos-x64.pkg')
assets = {a['name']: a for a in release['assets']}
manifest = {'version': tag.removeprefix('lifedrive-v'), 'tag': tag, 'source': release['html_url'], 'assets': []}
# An interrupted download never changes the active release.
with tempfile.TemporaryDirectory(prefix='.incoming-', dir=base) as temporary:
    stage = Path(temporary)
    for name in names:
        asset = assets[name]
        expected = asset.get('digest', '')
        if not expected.startswith('sha256:'):
            raise SystemExit(f'Missing official SHA-256 for {name}')
        print(f'Downloading {name}', flush=True)
        digest = hashlib.sha256()
        download_url = args.download_base.rstrip('/') + '/' + name if args.download_base else asset['browser_download_url']
        req = urllib.request.Request(download_url, headers={'User-Agent': 'LePan-Shanghai-Mirror'})
        with urllib.request.urlopen(req, timeout=90) as response, (stage / name).open('wb') as output:
            while chunk := response.read(1024 * 1024):
                digest.update(chunk)
                output.write(chunk)
        if (stage / name).stat().st_size != asset['size'] or digest.hexdigest() != expected[7:]:
            raise SystemExit(f'Official digest or size mismatch: {name}')
        manifest['assets'].append({'name': name, 'size': asset['size'], 'sha256': digest.hexdigest()})
        print(f'Verified {name}', flush=True)
    (stage / 'release.json').write_text(json.dumps(manifest, indent=2) + '\n')
    (stage / 'SHA256SUMS').write_text(''.join(f"{a['sha256']}  {a['name']}\n" for a in manifest['assets']))
    for p in stage.iterdir():
        p.chmod(0o644)
    stage.chmod(0o755)
    destination = base / tag
    if destination.exists():
        # Never silently replace a version already available to users.
        for p in stage.iterdir():
            if not (destination / p.name).is_file() or hashlib.sha256((destination / p.name).read_bytes()).digest() != hashlib.sha256(p.read_bytes()).digest():
                raise SystemExit(f'Existing release differs: {destination / p.name}')
    else:
        os.rename(stage, destination)
        stage.mkdir()  # Preserve TemporaryDirectory's cleanup contract.
    link = base / '.current-next'
    link.unlink(missing_ok=True)
    link.symlink_to(tag)
    os.replace(link, base / 'current')
print(f'Activated verified mirror {tag}', flush=True)
