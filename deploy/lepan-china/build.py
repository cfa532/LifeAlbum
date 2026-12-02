#!/usr/bin/env python3
"""Build only public LePan pages for the Shanghai static mirror."""
from pathlib import Path
import shutil

root = Path(__file__).resolve().parents[2]
source = root / 'apps/lepan-site'
out = root / 'deploy/lepan-china/dist'
# Filed for this Mainland host only; the global lepan.org pages carry no filing number.
icp_footer = '<p><a href="https://beian.miit.gov.cn/" target="_blank" rel="noopener">京ICP备2026073601号-1</a></p>'
(out / 'en').mkdir(parents=True, exist_ok=True)
(out / 'assets').mkdir(exist_ok=True)
shutil.copyfile(source / 'assets/icon.png', out / 'assets/icon.png')
shutil.copytree(source / 'assets/screens', out / 'assets/screens', dirs_exist_ok=True, ignore=shutil.ignore_patterns('.DS_Store'))
css = (source / 'style.css').read_text() + '\n.language-switch{white-space:nowrap}html[lang="zh-CN"] .home h1{letter-spacing:-.02em}html[lang="zh-CN"] body{font-family:system-ui,-apple-system,"PingFang SC","Microsoft YaHei",sans-serif}\n'
(out / 'style.css').write_text(css)
shutil.copyfile(source / 'site.js', out / 'site.js')
pages = ('index', 'support', 'privacy', 'delete-data')

def prepare(html, page, english=False):
    prefix = '/en/' if english else '/'
    # Mainland Android users install through YingYongBao; Google Play is not
    # reachable there, so the mirror points the store button at our listing.
    html = html.replace('https://play.google.com/store/apps/details?id=uk.inoku.lifedrive', 'https://sj.qq.com/appdetail/uk.inoku.lifedrive')
    html = html.replace('>Google Play <span aria-hidden="true">↗</span>', '>应用宝 <span aria-hidden="true">↗</span>')
    html = html.replace('无法使用 Google Play？把', '不方便使用应用宝？把')
    html = html.replace('No Google Play? Download the APK', 'No app store? Download the APK')
    # Only the chooser is mirrored in Shanghai; deeper files such as the APK stay on lepan.org.
    html = html.replace('href="https://lepan.org/download/"', 'href="/en/download/"' if english else 'href="/download/"')
    html = html.replace('href="./"', f'href="{prefix}"')
    for name in pages:
        html = html.replace(f'href="{name}.html"', f'href="{prefix}{name if name != "index" else ""}"')
    html = html.replace('href="style.css"', 'href="/style.css"').replace('src="site.js"', 'src="/site.js"').replace('href="assets/icon.png"', 'href="/assets/icon.png"').replace('src="assets/icon.png"', 'src="/assets/icon.png"').replace('src="assets/screens/', 'src="/assets/screens/')
    alternate = ('/' if english else '/en/') + (page if page != 'index' else '')
    label = '简体中文' if english else 'English'
    html = html.replace('</nav>', f'<a class="language-switch" href="{alternate}" lang="{"zh-CN" if english else "en"}" hreflang="{"zh-CN" if english else "en"}">{label}</a></nav>', 1)
    html = html.replace('</head>', f'<link rel="alternate" hreflang="zh-CN" href="https://lepan.org.cn/{page if page != "index" else ""}"><link rel="alternate" hreflang="en" href="https://lepan.org.cn/en/{page if page != "index" else ""}"></head>')
    # The Mainland footer carries no author/contact line; overseas pages keep the name.
    html = html.replace('<p>乐盘 · Tomás Hongo</p>', '').replace('<p>LePan by Tomás Hongo</p>', '')
    html = html.replace('</footer>', icp_footer + '</footer>')
    return html

for page in pages:
    english = (source / f'{page}.html').read_text()
    # This mirror has its own hosting provider; preserve the rest of the English policy.
    english = english.replace('Cloudflare hosts the pages on lepan.org;', 'Alibaba Cloud hosts this mirror at lepan.org.cn. Cloudflare hosts the pages on lepan.org;')
    (out / 'en' / f'{page}.html').write_text(prepare(english, page, True))


header = '''<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>{title} · 乐盘</title><link rel="icon" href="assets/icon.png"><link rel="stylesheet" href="style.css"></head><body><header><a class="brand" href="./"><img src="assets/icon.png" alt="">LePan <small>乐盘</small></a><nav aria-label="主导航"><a href="support.html">使用帮助</a><a href="privacy.html">隐私政策</a><a href="delete-data.html">删除数据</a></nav></header><main class="help-guide"><h1>{title}</h1>'''
footer = '''</main><footer><p>文件保存在你选择的兼容 Leither 节点上，不包含托管云存储账号。</p></footer></body></html>'''
# Chinese pages are shared with lepan.org: apps/lepan-site/i18n/zh-hans/.
for page in pages:
    (out / f'{page}.html').write_text(prepare((source / 'i18n/zh-hans' / f'{page}.html').read_text(), page))

# Static, same-origin download chooser; files are independently mirrored and verified.
for english in (False, True):
    title = 'Download LePan' if english else '下载乐盘'
    intro = 'Choose the computer that will store your files. Downloads are served directly from our Shanghai server.' if english else '为用于存储文件的电脑选择安装包，直接从上海服务器下载。'
    labels = [('Windows x64', 'Windows 10 / 11 / Server'), ('Mac with Apple silicon' if english else '搭载 Apple 芯片的 Mac', 'M1 / M2 / M3 / M4 / M5'), ('Mac with an Intel processor' if english else '搭载 Intel 处理器的 Mac', 'Intel Mac')]
    files = ['LePan-Setup-windows-x64.exe', 'LePan-Setup-macos-arm64.pkg', 'LePan-Setup-macos-x64.pkg']
    cards = ''.join(f'<section class="card"><h2>{name}</h2><p>{detail}</p><a class="button" href="/download/{filename}">{"Download" if english else "下载安装包"} ↓</a></section>' for (name, detail), filename in zip(labels, files))
    note = 'These are the original published installers. SHA-256 checksums and the mirrored release version are available below. Setup may still contact external services.' if english else '安装包与官方发布原件一致。下方提供 SHA-256 校验值和镜像版本信息。安装过程中仍可能连接外部服务。'
    content = f'<p class="lead">{intro}</p>{cards}<p>{note}</p><p><a href="/download/SHA256SUMS">SHA-256</a> · <a href="/download/release.json">{"Release information" if english else "镜像版本信息"}</a></p>'
    html = prepare(header.format(title=title) + content + footer, 'download', english)
    if english:
        html = html.replace('lang="zh-CN"', 'lang="en"', 1).replace('主导航','Main').replace('使用帮助','Support').replace('隐私政策','Privacy').replace('删除数据','Delete data').replace('文件保存在你选择的兼容 Leither 节点上，不包含托管云存储账号。','Storage on your own compatible Leither node. No hosted storage account is included.')
    folder = out / ('en/download' if english else 'download')
    folder.mkdir(parents=True, exist_ok=True)
    (folder / 'index.html').write_text(html)

# Web servers read these as another user: never ship owner-only files, whatever the umask was.
out.chmod(0o755)
for path in out.rglob('*'):
    path.chmod(0o755 if path.is_dir() else 0o644)
print('Built Chinese and English pages, including local download choosers, CSS, and icon.')
