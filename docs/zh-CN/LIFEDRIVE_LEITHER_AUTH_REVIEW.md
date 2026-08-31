# LifeDrive 使用 Leither 用户认证的方式

**目的：** 请 Leither 开发者确认 LifeDrive 是否正确使用了 Leither 的用户、登录、会话和 MiMei 权限系统。

## 1. 当前流程概览

```text
安装 LifeDrive
    ↓
输入用户名和密码
    ↓
auth.SetUserInfo(authorSID, {newname, newpass})
    ↓
从 authorSID 读取 UID
    ↓
创建 LifeDrive File MiMei
    ↓
MMSetRight(authorSID, driveMID, UID, 0x07276704)
    ↓
用户在网页调用 Login(username, password)
    ↓
Leither 返回 SID 和 UID
    ↓
每次文件操作先用 MMOpen(userSID, driveMID, version) 检查权限
```

## 2. 创建用户

LifeDrive 安装程序在 Leither 所在的服务器终端中让所有者输入用户名和密码，然后执行：

```lua
auth.SetUserInfo(authorSID, {
  newname = username,
  newpass = password
})
```

随后使用下面的调用取得 Leither UID：

```lua
lapi.GetVar(authorSID, "userid")
```

LifeDrive 不保存密码。密码只在安装进程的内存中短暂存在，并交给 `auth.SetUserInfo`。LifeDrive 本身只保存安装结果中的用户名和 UID。

AV1 用户名注册服务只接收用户名和 LifeDrive 应用 MID，不接收密码、UID、SID 或私钥。

## 3. 给用户授予 LifeDrive 权限

安装程序使用应用作者身份创建固定的 LifeDrive File MiMei：

```text
MMCreate(authorSID, appMID, "lifedrive.app-drive/v1", "lifeDrive", 1, 0x07276704)
```

然后把该 MiMei 的权限授予刚取得的 UID：

```text
MMSetRight(authorSID, driveMID, UID, 0x07276704)
```

`right` 是由多组 Linux 风格权限位组成的 `uint64`。每组中 `r=4`、`w=2`、`x=1`。当前 LifeDrive 对所有者使用固定值 `0x07276704`。

## 4. 网页登录

用户打开 LifeDrive 网页后，浏览器直接调用 Leither：

```text
Login(username, password)
```

LifeDrive 期望 Leither 返回：

```json
{
  "Sid": "临时会话 ID",
  "Uid": "稳定用户 ID"
}
```

浏览器把以下内容保存在 `sessionStorage`：

- SID
- UID
- 用户名

浏览器不保存密码。关闭浏览器会话后，`sessionStorage` 中的登录状态会消失。主动退出时，LifeDrive 先清除本地会话，再调用：

```text
Logout(SID, "LifeDrive owner logout")
```

## 5. 每次请求的权限检查

浏览器调用 LifeDrive MApp 时会发送登录得到的 SID。服务器按以下步骤检查权限：

1. 通过应用作者身份取得 `authorSID`。
2. 使用固定参数重新计算同一个 `driveMID`。
3. 查看文件时调用 `MMOpen(userSID, driveMID, "last")`。
4. 修改文件时调用 `MMOpen(userSID, driveMID, "cur")`。
5. 如果 `MMOpen` 失败，拒绝请求。
6. 如果成功，通过 `GetVar(userSID, "userid")` 取得当前用户 UID。

新创建的空 Drive 可能还没有 `last`。在这个特殊状态下，第一次只读检查会尝试打开同一 MiMei 的 `cur`，然后立即建立第一个已提交版本。

通过权限检查后，当前 LifeDrive 使用应用作者的 `authorSID` 执行实际的 Files 和 MiMei 修改操作。用户 SID 目前主要用于进入操作之前的原生 MiMei 权限检查。

## 6. 用户资料

用户资料不放在 LifeDrive 的文件目录中，而是使用一个独立的 File MiMei：

```text
ext:  lifedrive.user-profile/v1
mark: user-profile:<UID>
type: File
```

该 MiMei 的 MID 是 LifeDrive 对外使用的用户资料 ID。MiMei 内容是一个 JSON 对象：

```json
{
  "version": 3,
  "mid": "用户资料 MiMei MID",
  "display_name": "显示名称",
  "bio": "个人介绍",
  "avatar_cid": "可选的 IPFS CID",
  "avatar_media_type": "可选的图片类型",
  "updated_at": "更新时间"
}
```

用户名、密码、UID、SID 和权限值都不写入这个 JSON。

头像先上传为 IPFS 文件。更换头像时，LifeDrive 先对旧 CID 调用 `MMDelRef`，再对新 CID 调用 `MMAddRef`，最后通过 `MMBackup` 提交用户资料 MiMei。

## 7. 文件管理

当前一个 LifeDrive 安装只有一个主要的 File MiMei。文件夹和文件直接组成该 MiMei 的目录树，没有另外的文件数据库或 JSON 文件目录。

- 列表和读取使用已提交版本 `last`。
- 上传、建文件夹、重命名、移动、复制、回收站和删除修改工作目录。
- 一次完整修改结束后，LifeDrive 调用 `FilesFlush` 得到根 CID，再调用 `MFSetCid` 提交新的 MiMei 版本。
- 权限边界目前是整个 Drive MiMei，不是其中的单个普通文件。
- 如果多个 UID 被授予同一个 Drive MiMei 的权限，他们访问的是同一个文件树。
- 如果每个用户需要独立私有文件，应为每个用户创建独立的 File MiMei，并只给相应 UID 授权。

## 8. 请 Leither 开发者确认的问题

1. `auth.SetUserInfo(authorSID, {newname, newpass})` 是创建一个新用户、修改当前节点用户，还是修改 `authorSID` 对应身份的登录资料？
2. 同一个 Leither 节点是否可以用该接口创建多个可以同时存在的用户？如果不能，正确的多用户创建接口是什么？
3. 密码是否由 Leither 内部安全保存和验证？具体保存的是哈希、派生值还是其他凭据？
4. `Login(username, password)` 返回的 UID 是否永远对应 `MMSetRight` 使用的 UID？
5. `GetVar(SID, "userid")` 是否是从 SID 获取已认证 UID 的推荐方式？
6. SID 的有效期、续期和注销规则是什么？SID 过期以后，客户端是否必须重新调用 `Login`？
7. `MMSetRight` 是替换该 UID 的完整权限值，还是与已有权限合并？撤销权限的正确方法是什么？
8. `0x07276704` 中每一组权限位分别控制哪些 MiMei 操作？
9. 用 `MMOpen(userSID, mid, "last")` 检查读取权限、用 `MMOpen(userSID, mid, "cur")` 检查修改权限，是否是推荐用法？
10. 当前流程先用用户 SID 通过 `MMOpen`，随后使用 `authorSID` 执行实际文件修改。这个做法是否能正确执行 Leither 的每一类权限位？还是实际操作也应直接使用用户 SID？
11. MiMei 权限是否会跟随 backup、publish、同步和节点重启持久保存？
12. 如果需要对 Drive 内的单个文件设置不同权限，是否必须把该文件放入独立 MiMei？

## 9. 相关代码

- 用户创建和 Drive 授权：`apps/lifedrive-server/lifeDrive-owner.sh`
- 登录和浏览器会话：`apps/inoku-web-demo/src/leitherClient.ts`、`apps/inoku-web-demo/src/ownerAuth.ts`
- 每次请求的权限检查：`apps/lifedrive-server/access_entries.go`
- 用户资料和头像引用：`apps/lifedrive-server/profile_entries.go`
- 文件提交：`apps/lifedrive-server/mutation_entries.go`、`apps/lifedrive-server/upload_entries.go`
