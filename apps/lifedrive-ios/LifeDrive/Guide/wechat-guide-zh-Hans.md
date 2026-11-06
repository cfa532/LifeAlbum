# 微信备份设置和操作指南

## 在手机上启用此功能

1. 打开乐盘 → 设置 → 自动同步，开启「微信」。
2. 「已同步 → 聊天备份」中会出现微信。「备份微信」开关仍保持关闭。
3. 完成下面的节点和 Mac 设置后，再开启「备份微信」。

启用此功能时，如果「文件」中没有任何语言版本的微信指南，会创建英文版和当前应用语言版。只要已有其中一份指南，就不会创建或覆盖任何指南。关闭设置中的微信开关会隐藏已同步页面的微信项目并暂停后续备份，已有备份和指南会保留。

## 备份范围

Mac 会采集选定桌面账户中已有的聊天文字、图片、视频、文档及缓存语音，并使用聊天备份密码加密后上传。数据库密钥、图片密钥和备份密码不会发送到节点。手机首次解锁后会安全保存派生密钥。

先同步最近月份的聊天及其附件，再逐月向前备份历史记录。更新时，已有备份仍可查看。在聊天中点附件即可打开；完整历史同步完毕后，也可通过回形针浏览全部附件。缺失的原件需先在 Mac 微信中下载。SILK 语音会保留，可导出，但暂不支持应用内播放。

图片会按普通解码图片打开和分享，无需另行下载原文件；微信原始容器保留在备份中。文档保留原文件名和文件类型，供手机选择合适的应用打开。

再次打开聊天列表、聊天消息或附件列表时，会先显示已缓存的内容，再在后台刷新。聊天会保留已加载的历史记录和阅读位置。缓存页面以加密方式保存，重启应用后也能恢复。清除缓存或退出登录会移除这些本地副本，不影响节点上的备份。

在聊天顶部下拉可加载更早一个月的消息；在底部上拉可获取最新已备份的消息。顶部按钮同样可加载更早的消息。正常更新应用会保留加密聊天缓存；重启只会重建内存中的缓存。

原始 `.dat` 图片会保留；可查看的解码预览需要在 Mac 私下保存独立的图片密钥。本机缓存的本人、联系人、群组及发言人头像会单独加密并复用，每张最多 200 KB，不限制头像数量或总大小。

Windows 版本仍需开发和测试，下面的电脑步骤适用于 macOS。仅保存在手机上的历史记录，需要先用微信自身的迁移功能传到电脑。

## 准备 LifeDrive 节点

1. 安装或升级到包含加密聊天接收器的 LifeDrive 版本。节点不再需要单独安装微信接收服务，Mac 采集工具仍需单独安装。
2. 在手机「设置 → 我的设备」中添加设备，将邀请文件私下交给节点管理员。
3. 管理员以运行 LifeDrive 的用户执行以下命令。将目录占位符替换为实际账户服务安装目录和私有配置中的 `state_dir`。示例是 Linux AMD64，其他平台应使用对应的可执行文件名。

```sh
RECEIVER="<LifeDrive identity directory>/lifedrive-wechat-receiver-linux-amd64"
STATE_DIR="<identity configuration state_dir>"
"$RECEIVER" -configure -config "$STATE_DIR/wechat-receiver.json" \
  -invitation "/private/path/invitation.json"
```

4. 核对节点和手机显示的验证码，在手机批准「WeChat backup」。命令会创建私有设备文件、令牌文件和接收器配置，LifeDrive 会在约五秒内自动启动接收器。
5. 管理员将连接令牌和节点 SSH 地址私下交给 Mac 用户。不要把令牌粘贴到聊天或源码中。迁移旧安装时，应先停止原来的 `wci-serve.service`，释放 8787 端口；无需重启 Leither。

令牌文件通常是 `wechat-receiver.json` 同目录的 `wechat-token`。已有接收器可以用 `-device <原 device.json> -token-file <原令牌文件>` 替代 `-invitation`，保留原设备身份和档案。

## 准备 Mac

1. 将签名的 `WeChat Backup.app` 安装到 `~/Applications/`，将独立脚本 `wci-chat-push.sh` 安装到 `~/.local/bin/` 并赋予执行权限，确认可用 `sqlite3`。
2. 选择正确的微信账户，使用外部密钥工具在本机取得数据库密钥。LifeDrive 不包含密钥提取步骤；当前 macOS 工具需要单独设置并更改 SIP。数据库密钥应留在 Mac 上。

开始备份前，打开“系统设置 → 隐私与安全性 → 文件与文件夹 → WeChat Backup”，允许访问微信。此权限与 SIP 分开，必须由你亲自授权。日常备份读取已保存的密钥；打开数据库时出现“operation not permitted”并不表示需要关闭 SIP。如果更新工具后权限无法保持开启，请让安装管理员使用固定 Developer ID 签名的 `WeChat Backup.app` 应用包，重新打开系统设置并重新授予微信访问权限。

3. 在私有文件 `~/.wci-chat-password` 第一行保存聊天备份密码，并将它保存在密码管理器中。它与微信登录密码、连接令牌不同。
4. 用私有编辑器创建 `~/.wci-chat.env`，替换示例账户、数据库完整路径和令牌。`WCI_OWNER` 是实际微信 ID，不包含账户文件夹末尾的额外后缀。

```sh
WCI_OWNER='wxid_example'
WCI_DBDIR='/Users/yourname/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_example_abcd/db_storage'
WCI_TOKEN='<shared token from the node>'
WCI_KEYS="$HOME/.config/wxcli/config.json"
WCI_PASSWORD_FILE="$HOME/.wci-chat-password"
WCI_STATE="$HOME/.lifealbum-wechat/chat"
WCI_ENDPOINT='http://127.0.0.1:18787/chat-ingest'
```

5. 将这两个私有文件权限设为 600。保留 `~/.lifealbum-wechat/chat`，它保存档案加密参数。修改密码文件不会重设已有档案的密码。
6. 替换 SSH 用户名和节点地址，建立加密连接：

```sh
ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=60 \
  -L 18787:127.0.0.1:8787 <user>@<node-address>
```

保持连接开启。本地 HTTP 地址通过 SSH 隧道传输，不要改为远程明文 HTTP。也可以配置 `com.inoku.wci-tunnel.plist`，使用已有 SSH 密钥和节点地址自动重连。

## 首次备份

1. 在手机「已同步 → 聊天备份」中开启「备份微信」。
2. 确保 Mac 已连接节点，然后运行：

```sh
"$HOME/.local/bin/wci-chat-push.sh"
```

3. 等命令完成。在手机已同步页面下拉刷新，检查「上次备份」和「电脑」。
4. 打开微信项目，选择「输入聊天备份密码」，输入 Mac 上设置的密码并点「解锁」。
5. 打开会话，使用「加载更早的消息」查看更早月份。「搜索聊天」只筛选会话名称和最新消息预览，不会搜索全部历史消息。

配置好定时任务后，Mac 每分钟检查开关，发现开启后开始采集，之后保持开启时约每小时采集。照片和文件的「立即同步」按钮不会启动微信采集。

## 启用每小时备份

首次备份成功后，在包含 `com.inoku.wci-chat-push.plist` 的目录执行以下命令一次：

```sh
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
umask 077
touch "$HOME/Library/Logs/wci-chat-push.log"
sed "s|__HOME__|$HOME|g" com.inoku.wci-chat-push.plist \
  > "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
launchctl bootstrap "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.inoku.wci-chat-push.plist"
```

Mac 必须已登录、处于唤醒状态并能连接节点。任务每分钟检查开关，发现开启时开始采集，之后约每小时采集；睡眠中的电脑无法严格按小时执行。运行结果保存在 `~/Library/Logs/wci-chat-push.log`。

## 日常操作和故障处理

- 立即备份：保持「备份微信」开启，在 Mac 手动运行采集脚本。
- 暂停：关闭已同步页面的「备份微信」。正在执行的采集可能仍会完成。关闭自动同步设置中的微信，还会隐藏其项目。
- 重新显示：在自动同步设置中开启微信，然后在准备好后重新开启已同步中的「备份微信」。原指南保持不变。
- 重启后：登录 Mac，恢复 SSH 隧道，或等待已配置的隧道任务自动重连。节点接收器会随 LifeDrive 服务运行。
- 备份时间未更新时，检查电脑连接并手动运行脚本查看错误。连接失败不等于备份开关已关闭。
- 令牌错误时，核对 Mac 和节点的私有令牌；数据库错误时，检查账户、路径和密钥；密码错误时，使用该档案最初的聊天备份密码。
- 上次备份时间表示成功接收档案，包括没有新消息的运行；它不能证明电脑上有手机的全部历史记录。发布尚未完成时，稍后再次刷新。
- 保留密码和档案状态文件夹。新手机需要再次解锁档案。在「我的设备」撤销接收器权限，不会删除已保存的备份。
