#!/usr/bin/env python3
"""Build an allowlisted public help-site payload for Cloudflare Static Assets."""
from pathlib import Path
import shutil

base = Path(__file__).resolve().parent
source = base.parents[1] / "apps/lepan-site"
output = base / "dist/help-site"
pages = ("index", "support", "privacy", "delete-data")
screens = sorted(path.name for path in (source / "assets/screens").glob("*.jpg"))
allowed = {f"{name}.html" for name in pages} | {"help-assets/style.css", "help-assets/site.js", "help-assets/icon.png"} | {f"help-assets/screens/{name}" for name in screens}
if output.exists():
    unexpected = {str(path.relative_to(output)) for path in output.rglob("*") if path.is_file()} - allowed
    if unexpected:
        raise SystemExit(f"Unexpected files in public output; refusing to publish: {sorted(unexpected)}")
(output / "help-assets/screens").mkdir(parents=True, exist_ok=True)
for name in pages:
    html = (source / f"{name}.html").read_text()
    for target in pages:
        html = html.replace(f'href="{target}.html"', f'href="/{target}"')
    html = html.replace('href="style.css"', 'href="/help-assets/style.css"')
    html = html.replace('src="site.js"', 'src="/help-assets/site.js"')
    html = html.replace('href="assets/icon.png"', 'href="/help-assets/icon.png"')
    html = html.replace('src="assets/icon.png"', 'src="/help-assets/icon.png"')
    html = html.replace('src="assets/screens/', 'src="/help-assets/screens/')
    (output / f"{name}.html").write_text(html)
shutil.copyfile(source / "style.css", output / "help-assets/style.css")
shutil.copyfile(source / "site.js", output / "help-assets/site.js")
shutil.copyfile(source / "assets/icon.png", output / "help-assets/icon.png")
for name in screens:
    shutil.copyfile(source / "assets/screens" / name, output / "help-assets/screens" / name)
print(f"Prepared public homepage, three help pages, stylesheet, script, app icon, and {len(screens)} app screenshots.")
