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
pages = ('index', 'support', 'privacy', 'delete-data')

def prepare(html, page, english=False):
    prefix = '/en/' if english else '/'
    html = html.replace('https://lepan.org/download/', '/en/download/' if english else '/download/')
    html = html.replace('href="./"', f'href="{prefix}"')
    for name in pages:
        html = html.replace(f'href="{name}.html"', f'href="{prefix}{name if name != "index" else ""}"')
    html = html.replace('href="style.css"', 'href="/style.css"').replace('href="assets/icon.png"', 'href="/assets/icon.png"').replace('src="assets/icon.png"', 'src="/assets/icon.png"').replace('src="assets/screens/', 'src="/assets/screens/')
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

'Good to know':'使用前，了解这些','Your files stay on your own computer (or another compatible Leither node), not on someone else’s servers. Storage space is whatever your node’s disk holds, and the node needs to be on and online for you to reach it remotely. You choose what to upload and when automatic backup runs.':'你的文件保存在自己的电脑（或其他兼容的 Leither 节点）上，而不是别人的服务器里。存储空间取决于节点的硬盘容量；远程访问时，节点需要保持开机联网。上传哪些内容、何时自动备份，都由你决定。',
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
contents = {
'support': ('使用帮助', '''
<p class="lead">安装你的私人网盘，连接设备，整理文件与备份。</p><p>乐盘连接到你或你信任的管理员运营的 Leither 节点。存储电脑需要保持开机和联网。</p>
<h2>1. 安装与设置</h2><p>在存储电脑上打开<a href="https://lepan.org/download/">下载页面</a>，选择 Windows x64、Apple 芯片 Mac 或 Intel Mac 安装包。Windows 中打开安装程序并确认管理员提示；macOS 中打开安装包，运行“LePan Setup”，按终端提示完成安装。安装包自带 Node.js。</p><p>Linux 或命令行用户需要 Node.js 18 或更新版本，然后以运行 Leither 的普通用户执行：</p><pre><code>npx --yes @inoku/lepan@latest</code></pre><p>按提示设置存储空间。若尚未启用手机设置，执行：</p><pre><code>npx --yes @inoku/lepan@latest --upgrade --household</code></pre><p>从节点管理员或适合你设备的发布渠道获取手机应用。邀请文件本身不会安装应用。</p>
<h2>2. 连接手机</h2><p>通过私密方式将完整设置邀请传到手机。首次设置邀请十分钟后过期。打开乐盘设置页面，或进入“设置 → 设置用户”，填写姓名和设备名称，再粘贴节点身份或选择身份文件。首位用户成为节点管理员。</p><p>加入现有节点时，导入管理员的邀请。新用户拥有独立网盘；已有用户的新设备需要现有设备批准。按需允许本地网络、照片、文件夹和相机访问。</p>
<h2>3. 连接其他设备与浏览器</h2><p>在有设备管理权限的手机上进入“设置 → 我的设备 → 配对其他设备”。私密传送邀请，新设备导入后，对比匹配码并在现有设备上批准。</p><p>连接浏览器：在手机中选择“我的设备 → 配对浏览器”，在与节点同一局域网的电脑上打开提供的网址，再用手机扫描二维码并批准。</p><p>管理员可通过“邀请其他用户”为他人创建独立网盘。请在“我的设备”中定期检查或移除访问权限。</p>
<h2>4. 整理、下载与分享</h2><p>在“文件”中上传、浏览、新建文件夹，使用项目菜单重命名、移动、复制或下载。“已同步”中按来源设备显示照片与文件夹备份。“文件回收站”和“备份回收站”分别管理已删除项目，可恢复或永久删除。</p><p>分享文件或文件夹前，请检查链接的密码、有效期和访问限制。分享链接不会让接收者访问网盘的其他内容。iOS 可在设置中启用“文件集成”，通过 Apple“文件”应用访问网盘，这与自动备份相互独立。</p>
<h2>5. 照片和文件夹备份</h2><p>进入“设置 → 自动同步”，选择照片、视频或文件夹备份，授予需要的权限，检查网络选项并选择“立即同步”。首次大量传输时请保持应用打开，并在“已同步”中确认完成。</p><p>自动同步不会删除手机原件，只包含已授权的照片和所选文件夹。后台执行取决于系统调度、电量、网络和节点状态。暂停时可重新打开应用或选择“立即同步”。“停止同步”仅停止当前任务；关闭相应开关才能禁用后续备份。已保存的副本会保留。</p>
<h2>6. 常见问题</h2><p>节点无法连接时，检查电脑是否开机、Leither 是否运行、网络与本地网络权限是否正常，先尝试同一局域网。外网访问还取决于节点网络配置。</p><p>邀请过期时请管理员重新生成。如果首次认领已开始后断网，请保留手机上的应用并重新导入原邀请，以保留待完成的设备密钥。</p><p>备份缺失时检查照片权限、文件夹授权、自动同步来源和节点空间。手机丢失时，用剩余管理设备配对新手机，再移除丢失设备权限。移除权限不会远程擦除已下载副本；所有设备丢失时请联系节点管理员，没有普通密码重置流程。</p><h2>更新</h2><p>手机应用通过原发布渠道更新。节点管理员在存储电脑上执行：</p><pre><code>npx --yes @inoku/lepan@latest --upgrade</code></pre><p>升级保留用户、设备密钥、文件和备份，不会重启 Leither。升级后重新加载浏览器客户端。参阅<a href="privacy.html">隐私政策</a>和<a href="delete-data.html">删除数据</a>。</p>'''),
'delete-data': ('删除你的数据', '''
<p class="lead">分别管理网盘文件、设备副本和客服记录。</p><p>卸载乐盘不会删除节点文件或用户身份。需要删除文件时，请在仍有访问权限时操作，先保存你想保留的副本。</p>
<h2>1. 停止自动备份</h2><p>在每台备份设备的“设置 → 自动同步”中关闭照片、视频和相关文件夹备份，移除不再需要的同步来源。任务进行中可选择“停止同步”。停止备份不会删除已有副本；先禁用来源可避免删除后再次上传。</p>
<h2>2. 删除节点文件与备份</h2><p>在“文件”或“已同步”中选择项目移入回收站，再进入对应的“文件回收站”或“备份回收站”，检查后永久删除。误删时可先恢复；只有确认删除全部内容时才清空回收站。</p><p class="note">永久删除后无法通过回收站恢复。删除节点副本不会删除手机原件或他人已下载的副本。</p><p>额外副本、快照与保留规则由节点运营者控制，请联系管理员处理。乐盘无法擦除独立接收者持有的副本。</p>
<h2>3. 移除设备访问</h2><p>完成需要网盘权限的操作后，在“设置 → 忘记此设备”中确认，移除本机保存的身份及关联本地数据，并停止备份。此操作不删除节点上的用户身份与文件；再次使用需要重新配对。</p><p>在具有设备管理权限的设备上，进入“设置 → 我的设备”，选中其他设备并移除访问。此操作阻止后续访问，不会远程删除其已下载的文件。为避免失去访问权，乐盘可能要求先配对替代手机和管理设备。对已撤销设备执行“忘记”只移除列表记录。</p>
<h2>4. 清除设备上的其他副本</h2><p><strong>iPhone 与 iPad：</strong>先“忘记此设备”再卸载，因为 iOS 钥匙串凭据可能在重装后保留。卸载删除应用私有容器数据；导出到照片、“文件”或其他应用的内容，以及“最近删除”内容，需另行删除。</p><p><strong>Android：</strong>先“忘记此设备”，再卸载或通过系统设置清除应用存储。下载、图片、视频和其他应用中的导出文件及回收站需单独处理。</p><p><strong>电脑与浏览器：</strong>用文件管理器删除下载文件。清除浏览器网站数据不会删除节点文件和下载文件夹内容。通过授权设备的“我的设备 → 移除访问”撤销浏览器权限。</p>
<h2>5. 请求删除其他记录</h2><p>删除节点用户身份、关联记录或无法自行删除的副本，请联系节点管理员并说明用户与数据范围。开发者无法代你管理独立运营的节点。</p><p>删除开发者持有的客服邮件记录，请联系 <a href="mailto:cfa532@yahoo.com?subject=LePan%20data%20deletion%20request">cfa532@yahoo.com</a>，说明相关邮件和联系时使用的邮箱。我们可能要求核实请求；请勿发送密码、私钥、身份文件、邀请或个人证件。</p><p>核实后可删除客服记录，但法律或安全义务要求保留的除外。节点保留规则由运营者决定；其他应用、接收者和独立节点中的副本需分别处理。</p><p>另见<a href="privacy.html">隐私政策</a>及<a href="support.html">使用帮助</a>。</p>'''),
'privacy': ('隐私政策', '''
<p class="eyebrow">适用于上海镜像站及乐盘应用 · 2026 年 10 月 23 日</p><p class="lead">乐盘是私人文件管理与备份应用。</p><p>本政策涵盖 iOS、Android 应用（标识 <code>uk.inoku.lifedrive</code>）及此帮助网站。早期版本可能显示 LeDrive。隐私问题请联系 <a href="mailto:cfa532@yahoo.com?subject=LePan%20privacy">cfa532@yahoo.com</a>。</p>
<h2>存储与运营者</h2><p>乐盘连接到你选择的兼容 Leither 节点，可由你或邀请你的管理员运营。运营者控制存储文件、访问权限、保留期限及向其他节点复制的行为。开发者不会自动获得独立节点上的文件，也无法代你管理或删除这些节点。</p>
<h2>应用处理的信息</h2><ul><li>你打开、上传、分享或选择备份的文件、照片、视频、音频和文档，以及文件名、路径、大小、日期、内容标识和嵌入元数据。</li><li>照片原始元数据可能包含拍摄地点。在受支持的 Android 版本中，应用会请求媒体位置访问以保留这些元数据，不跟踪设备实时位置。</li><li>节点与用户标识、加密公钥、设备标识、设备名、权限及你提供的个人资料，用于身份验证、配对和文件访问。</li><li>本地凭据、设置、预览、缓存列表、备份回执、传输进度及用于断点续传的临时副本。</li><li>查找或连接节点时，节点与发现服务可能看到 IP 地址及所请求的节点标识。</li></ul>
<h2>用途与选择</h2><p>这些信息用于文件管理、预览、可选备份、配对、身份验证、主动分享和传输恢复。手机应用不包含广告或第三方分析 SDK，不出售用户数据，也不用于定向广告。</p><p>照片与视频权限用于选择、上传或备份媒体；自动备份需主动开启，可能在后台运行。文件夹权限通过系统选择器授予，不允许读取其他应用私有存储。媒体位置权限在授权时用于保留照片原始位置信息。</p><p>iOS 可选“文件集成”将所选网盘显示在 Apple“文件”应用中。相机用于扫描配对和登录二维码，不为分析录制影像。通知及后台任务提示用于显示传输状态。网络权限连接节点，iOS 本地网络权限访问附近节点。</p><p>你可在系统设置更改权限，关闭自动同步、移除文件夹、停止同步或忘记设备。</p>
<h2>传输与分享</h2><p>文件和相关元数据发送到你选择的节点。公共节点发现服务（包括通过 lepan.org 访问的服务）接收网络请求及查找节点地址所需的节点标识。创建分享链接或导出文件会向所选接收者或应用提供内容。节点复制及接收者制作的副本由手机应用之外的主体控制。</p>
<h2>安全</h2><p>身份凭据使用 iOS 钥匙串或受 Android Keystore 保护的加密保存。受支持的家庭用户请求采用认证加密或固定 HTTPS 连接。部分发现、旧版和直接文件访问路径使用 HTTP，因此乐盘不承诺所有流量或存储文件均为端到端加密。安全性还取决于节点和网络配置。请保护邀请文件、私钥和分享链接。</p>
<h2>保留与删除</h2><p>本地缓存、传输状态和设置在运行需要时保留。“忘记此设备”移除保存的身份、停止任务并清除关联缓存和传输状态。卸载清除应用私有容器数据，不删除导出文件或节点副本。iOS 钥匙串凭据可能在重装后保留，请先忘记设备。Android 也可通过系统设置清除应用存储。</p><p>节点文件按节点控制和保留规则删除，回收站项目可能需要永久删除。独立接收者下载或复制的副本可能保留。详见<a href="delete-data.html">删除数据</a>；独立节点的请求也需联系运营者。</p>
<h2>客服与网站</h2><p>你发邮件时，我们收到邮箱及邮件内容，用于回应和解决问题，并在客服、安全或法律需要期间保留。你可请求删除客服邮件。本静态网站没有广告、分析脚本或联系表单数据库。</p><p>lepan.org.cn 镜像由阿里云上海服务器托管；lepan.org 由 Cloudflare 托管；GitHub Pages 为旧应用链接提供版本。服务提供商可能处理技术请求数据。请参阅<a href="https://www.aliyun.com/">阿里云网站</a>所公布的隐私政策、<a href="https://www.cloudflare.com/privacypolicy/">Cloudflare 隐私政策</a>与<a href="https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement">GitHub 隐私声明</a>。邮件由相关邮件服务商处理。</p>
<h2>儿童</h2><p>乐盘是面向自行管理存储或获准使用节点的成年人的通用存储工具，不以儿童为目标用户。</p><h2>政策变更</h2><p>更新会在本页公布，并注明新的生效日期。如有疑问，请联系上述邮箱。</p>''')}
for page, (title, content) in contents.items():
    (out / f'{page}.html').write_text(prepare(header.format(title=title) + content + footer, page))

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

print('Built Chinese and English pages, including local download choosers, CSS, and icon.')
