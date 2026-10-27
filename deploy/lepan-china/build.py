#!/usr/bin/env python3
"""Build only public LePan pages for the Shanghai static mirror."""
from pathlib import Path
import shutil

root = Path(__file__).resolve().parents[2]
source = root / 'apps/lepan-site'
out = root / 'deploy/lepan-china/dist'
(out / 'en').mkdir(parents=True, exist_ok=True)
(out / 'assets').mkdir(exist_ok=True)
shutil.copyfile(source / 'assets/icon.png', out / 'assets/icon.png')
shutil.copytree(source / 'assets/screens', out / 'assets/screens', dirs_exist_ok=True)
css = (source / 'style.css').read_text() + '\n.language-switch{white-space:nowrap}html[lang="zh-CN"] .home h1{letter-spacing:-.02em}html[lang="zh-CN"] body{font-family:system-ui,-apple-system,"PingFang SC","Microsoft YaHei",sans-serif}\n'
(out / 'style.css').write_text(css)
shutil.copyfile(source / 'site.js', out / 'site.js')
pages = ('index', 'support', 'privacy', 'delete-data')

def prepare(html, page, english=False):
    prefix = '/en/' if english else '/'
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
    return html

for page in pages:
    english = (source / f'{page}.html').read_text()
    # This mirror has its own hosting provider; preserve the rest of the English policy.
    english = english.replace('Cloudflare hosts the pages on lepan.org;', 'Alibaba Cloud hosts this mirror at lepan.org.cn. Cloudflare hosts the pages on lepan.org;')
    (out / 'en' / f'{page}.html').write_text(prepare(english, page, True))

translations = {
'Turn your computer into a private NAS · LePan':'把电脑变成私人 NAS · 乐盘',
'LePan turns your computer into a private, lightweight NAS. Save files from all your devices, back up your phone’s photos, files and chats, bring your network drives into one app, and reach it all from anywhere.':'乐盘把你的电脑变成一台私人轻量 NAS：保存所有设备上的文件，备份手机里的照片、文件和聊天记录，把各个网盘整合进一个应用，随时随地访问。',
'Turn your computer<br><span>into a private NAS.</span>':'把你的电脑，<br><span>变成私人 NAS。</span>',
'Every file, from every device,<br>in one place you own.':'所有设备的文件，<br>都存进你自己的空间。',
'LePan turns a personal computer into a lightweight personal storage node, a convenient NAS. Save files to it from all your devices, back up photos, files and chats from your phones, bring your other network drives into the same app — and reach everything from anywhere.':'乐盘把一台个人电脑变成轻量的个人存储节点，一台方便好用的 NAS。所有设备上的文件都能存进去，手机里的照片、文件和聊天记录可以备份，其他网盘也能整合进同一个应用——在哪里都能访问。',
'Get started':'开始使用','Free to use. No ads or in-app purchases.':'免费使用，无广告，无应用内购买。',
# App tour carousel (real screenshots). Titles carry markup context so short words only match there.
'A tour of the LePan app':'乐盘应用导览','Previous screen':'上一屏','Next screen':'下一屏',
'Show screen 1"':'显示第 1 屏"','Show screen 2"':'显示第 2 屏"','Show screen 3"':'显示第 3 屏"','Show screen 4"':'显示第 4 屏"','Show screen 5"':'显示第 5 屏"','Show screen 6"':'显示第 6 屏"','Show screen 7"':'显示第 7 屏"','Show screen 8"':'显示第 8 屏"','of 8"':'/ 8"',
'All your files in one place — folders, photos, videos and documents, with network drives like your NAS shares right alongside.':'文件夹、照片、视频和文档集中在一处，NAS 共享等网盘也一并显示。','<strong>Files</strong>':'<strong>文件</strong>','alt="LePan Files screen"':'alt="乐盘文件界面"',
'Every backup, grouped by type: photos and files from each of your phones, kept on your own computer.':'所有备份按类型归类：每部手机的照片和文件，都保存在你自己的电脑上。','<strong>Synced devices</strong>':'<strong>已同步设备</strong>','alt="LePan Synced devices screen"':'alt="乐盘已同步设备界面"',
'Each phone gets its own backup folder. Auto sync keeps it up to date, or tap Sync now.':'每部手机都有独立的备份文件夹。开启自动同步即可保持最新，也可以点按立即同步。','<strong>Photo backup</strong>':'<strong>照片备份</strong>','alt="LePan Photo backup screen"':'alt="乐盘照片备份界面"',
'Send a link to any file or folder, see how often it was opened and revoke it anytime — or ask others to send files to you.':'为文件或文件夹创建分享链接，查看打开次数，随时撤销；也可以请别人把文件发给你。','<strong>Share &amp; receive</strong>':'<strong>分享与接收</strong>','alt="LePan Share &amp; receive screen"':'alt="乐盘分享与接收界面"',
'Manage your devices, see which node you are on, and show LePan inside the Apple Files app.':'管理你的设备，查看所连接的节点，还可以在 Apple“文件”中显示乐盘。','<strong>Settings</strong>':'<strong>设置</strong>','alt="LePan Settings screen"':'alt="乐盘设置界面"',
'Back up photos and videos automatically, plus any iPhone folders you choose, like Downloads.':'自动备份照片和视频，以及你选择的 iPhone 文件夹，例如 Downloads。','<strong>Auto sync</strong>':'<strong>自动同步</strong>','alt="LePan Auto sync screen"':'alt="乐盘自动同步界面"',
'Pair a phone in seconds: scan the QR code from your computer, choose an identity file, or paste an invitation.':'几秒完成配对：扫描电脑上显示的二维码、选择身份文件，或粘贴邀请。','<strong>Connect a phone</strong>':'<strong>连接手机</strong>','alt="LePan Connect a phone screen"':'alt="乐盘连接手机界面"',
'Install LePan on a computer, connect your phone, then add more devices and people.':'在电脑上安装乐盘，连接手机，再添加更多设备和家人。','<strong>Three steps to start</strong>':'<strong>三步上手</strong>','alt="LePan Three steps to start screen"':'alt="乐盘三步上手界面"',
'Share &amp; receive.':'分享与接收。','Share files with a link, or let others upload files to a folder you choose on your node.':'用链接分享文件，也能让别人把文件上传到你节点上指定的文件夹。','Previous features':'上一项','More features':'更多功能','aria-label="What LePan does"':'aria-label="乐盘能做什么"',
'What LePan does':'乐盘能做什么','Your own private cloud, without the monthly bill.':'属于你自己的私有云，不用按月付费。',
'A private NAS on your computer.':'电脑变身私人 NAS。','Install LePan on a Windows or macOS computer and its disk becomes your own storage node — no extra hardware, no cloud subscription.':'在 Windows 或 macOS 电脑上安装乐盘，它的硬盘就成了你自己的存储节点——无需额外硬件，无需订阅云服务。',
'Save from every device.':'保存每台设备的文件。','Upload any file from your phones, tablets and computers to the node, then browse, search and organize it all in one place.':'把手机、平板和电脑上的任何文件上传到节点，在同一个地方浏览、搜索和整理。',
'Back up your phone.':'备份你的手机。','Automatically back up photos, videos, files and chat files from your phone, and keep the originals on the device.':'自动备份手机里的照片、视频、文件和聊天文件，同时保留手机上的原始文件。',
'All drives, one app, anywhere.':'多个网盘，一个应用，随处访问。','Bring your network drives into LePan alongside your node, and open your files from home, the office or on the go.':'把你的网盘和节点一起整合进乐盘，在家、在公司或在路上都能打开你的文件。',

'Good to know':'使用前，了解这些','Your files stay on your own computer, not on someone else’s servers.':'文件保存在你自己的电脑上，不在别人的服务器里。','Storage space is whatever the computer’s disk holds.':'存储空间取决于电脑的硬盘容量。','Keep the computer on and online.':'电脑需要保持开机和联网。','To use LePan away from home, open the Leither port (4800 by default) to the internet. Otherwise it works only on your home network.':'要在外面使用乐盘，需要把 Leither 端口（默认 4800）开放到互联网，否则只能在家里的局域网中使用。',
'Support':'使用帮助','Privacy':'隐私政策','Delete data':'删除数据','Main':'主导航',
'LePan by Tomás Hongo':'乐盘 · Tomás Hongo',
'Files are stored on your own node, built on Leither. No hosted storage account is included.':'文件存储在你自己的节点上，基于 Leither 构建，不包含托管云存储账号。',
}
zh = (source / 'index.html').read_text().replace('lang="en"','lang="zh-CN"')
for en, cn in translations.items():
    zh = zh.replace(en, cn)
(out / 'index.html').write_text(prepare(zh, 'index'))

header = '''<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>{title} · 乐盘</title><link rel="icon" href="assets/icon.png"><link rel="stylesheet" href="style.css"></head><body><header><a class="brand" href="./"><img src="assets/icon.png" alt="">LePan <small>乐盘</small></a><nav aria-label="主导航"><a href="support.html">使用帮助</a><a href="privacy.html">隐私政策</a><a href="delete-data.html">删除数据</a></nav></header><main class="help-guide"><h1>{title}</h1>'''
footer = '''</main><footer><p>乐盘 · Tomás Hongo · <a href="mailto:cfa532@yahoo.com">cfa532@yahoo.com</a></p><p>文件保存在你选择的兼容 Leither 节点上，不包含托管云存储账号。</p></footer></body></html>'''
# The Chinese help, privacy and deletion pages are full pages kept beside this script.
for page in ('support', 'privacy', 'delete-data'):
    (out / f'{page}.html').write_text(prepare((Path(__file__).resolve().parent / f'{page}.zh.html').read_text(), page))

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
        html = html.replace('lang="zh-CN"', 'lang="en"', 1).replace('主导航','Main').replace('使用帮助','Support').replace('隐私政策','Privacy').replace('删除数据','Delete data').replace('乐盘 · Tomás Hongo','LePan by Tomás Hongo').replace('文件保存在你选择的兼容 Leither 节点上，不包含托管云存储账号。','Storage on your own compatible Leither node. No hosted storage account is included.')
    folder = out / ('en/download' if english else 'download')
    folder.mkdir(parents=True, exist_ok=True)
    (folder / 'index.html').write_text(html)

# Web servers read these as another user: never ship owner-only files, whatever the umask was.
out.chmod(0o755)
for path in out.rglob('*'):
    path.chmod(0o755 if path.is_dir() else 0o644)
print('Built Chinese and English pages, including local download choosers, CSS, and icon.')
