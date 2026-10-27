#!/usr/bin/env python3
"""Build an allowlisted public help-site payload for Cloudflare Static Assets.

English pages come from apps/lepan-site/*.html and are served at /, /support, ...
Other languages come from apps/lepan-site/i18n/<lang>/*.html and are served at
/<lang>/, /<lang>/support, ... Every page gets a language menu and hreflang links.
"""
from pathlib import Path
import shutil

base = Path(__file__).resolve().parent
source = base.parents[1] / "apps/lepan-site"
output = base / "dist/help-site"
pages = ("index", "support", "privacy", "delete-data")
# (path prefix, html lang, label, menu aria-label, source folder)
languages = (
    ("", "en", "English", "Language", source),
    ("zh-hans", "zh-Hans", "简体中文", "语言", source / "i18n/zh-hans"),
    ("zh-hant", "zh-Hant", "繁體中文", "語言", source / "i18n/zh-hant"),
    ("ja", "ja", "日本語", "言語", source / "i18n/ja"),
)
screens = sorted(path.name for path in (source / "assets/screens").glob("*.jpg"))


def page_url(prefix, page):
    root = f"/{prefix}/" if prefix else "/"
    return root if page == "index" else f"{root}{page}"


def output_name(prefix, page):
    return f"{prefix}/{page}.html" if prefix else f"{page}.html"


allowed = {output_name(prefix, page) for prefix, *_ in languages for page in pages}
allowed |= {"help-assets/style.css", "help-assets/site.js", "help-assets/icon.png"}
allowed |= {f"help-assets/screens/{name}" for name in screens}
if output.exists():
    unexpected = {str(path.relative_to(output)) for path in output.rglob("*") if path.is_file()} - allowed
    if unexpected:
        raise SystemExit(f"Unexpected files in public output; refusing to publish: {sorted(unexpected)}")

globe = ('<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.7">'
         '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9'
         'c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"/></svg>')


def language_menu(current, page):
    label, aria = next((l, a) for p, _, l, a, _ in languages if p == current)
    current_mark = ' aria-current="true"'
    items = "".join(
        f'<li><a href="{page_url(prefix, page)}" hreflang="{tag}" lang="{tag}"'
        f'{current_mark if prefix == current else ""}>{name}</a></li>'
        for prefix, tag, name, _, _ in languages)
    return (f'<details class="lang-menu"><summary aria-label="{aria}: {label}">{globe}'
            f'<span>{label}</span></summary><ul>{items}</ul></details>')


alternates = lambda page: "".join(
    f'<link rel="alternate" hreflang="{tag}" href="https://lepan.org{page_url(prefix, page)}">'
    for prefix, tag, *_ in languages) + f'<link rel="alternate" hreflang="x-default" href="https://lepan.org{page_url("", page)}">'

(output / "help-assets/screens").mkdir(parents=True, exist_ok=True)
for prefix, tag, _, _, folder in languages:
    if prefix:
        (output / prefix).mkdir(exist_ok=True)
    for name in pages:
        html = (folder / f"{name}.html").read_text()
        html = html.replace('<html lang="zh-CN">', f'<html lang="{tag}">')
        for target in pages:
            html = html.replace(f'href="{target}.html"', f'href="{page_url(prefix, target)}"')
        html = html.replace('href="./"', f'href="{page_url(prefix, "index")}"')
        html = html.replace('href="style.css"', 'href="/help-assets/style.css"')
        html = html.replace('src="site.js"', 'src="/help-assets/site.js"')
        html = html.replace('href="assets/icon.png"', 'href="/help-assets/icon.png"')
        html = html.replace('src="assets/icon.png"', 'src="/help-assets/icon.png"')
        html = html.replace('src="assets/screens/', 'src="/help-assets/screens/')
        if "</nav>" not in html or "</head>" not in html:
            raise SystemExit(f"{folder / name}.html lacks a nav or head")
        html = html.replace("</nav>", language_menu(prefix, name) + "</nav>", 1)
        html = html.replace("</head>", alternates(name) + "</head>", 1)
        (output / output_name(prefix, name)).write_text(html)
shutil.copyfile(source / "style.css", output / "help-assets/style.css")
shutil.copyfile(source / "site.js", output / "help-assets/site.js")
shutil.copyfile(source / "assets/icon.png", output / "help-assets/icon.png")
for name in screens:
    shutil.copyfile(source / "assets/screens" / name, output / "help-assets/screens" / name)
print(f"Prepared {len(pages)} pages in {len(languages)} languages, stylesheet, script, app icon, and {len(screens)} app screenshots.")
