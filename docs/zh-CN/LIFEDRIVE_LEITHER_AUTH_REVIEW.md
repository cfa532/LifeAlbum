# LifeDrive 使用 Leither 密钥认证的方式

**适用版本：** Leither V0.24.11 或更高版本
**目的：** 说明 LifeDrive 如何使用 `sodiumv2` 密钥、PPT、SID 与弥媒原生权限完成无密码登录。

## 1. 当前流程

```text
安装 LifeDrive
    ↓
Leither 生成设备专用 Ed25519 sodiumv2 密钥和自签证书
    ↓
Leither 签发并验证第一张 CertFor=Self PPT
    ↓
安装程序读取 PPT 的 SignerID（设备 UID）
    ↓
MMSetRight(authorSID, driveMID, deviceUID, 0x07276704)
    ↓
用户把设备身份文件导入浏览器一次
    ↓
浏览器将私钥转换成不可导出的 WebCrypto CryptoKey
    ↓
每次登录在本地签发 15 分钟 PPT
    ↓
LoginWithPPT → GetVar(SID, "userid") → 权限检查
```

用户名密码注册、`auth.SetUserInfo(newpass)` 和 `Login(username, password)` 已从 LifeDrive 删除。公开名称只用于 `<name>.inoku.uk` 地址，不参与认证。

## 2. 设备身份文件

`lifeDrive-owner.sh` 只使用 Leither 官方 `genkey`、`gencert`、`signppt` 和 `verifyppt` 生成与验证身份。安装程序随后生成权限为 `0600` 的 `lifedrive-device-identity` JSON 文件，内容包括：

- 设备的稳定 key UID；
- 该身份获准访问的 LifeDrive App MID；
- 设备标签和公开 LifeDrive 名称；
- `sodiumv2` 公钥和私钥；
- Leither 已编码的证书 `SignerInfo`。

身份文件不进入 LifeDrive 应用目录、Git 仓库、公开安装包、AV1 请求或日志。用户应安全传输，导入一次，并把原文件作为离线恢复副本保存。

浏览器导入后只在 IndexedDB 中保存不可导出的 `CryptoKey` 和公开元数据，不保存原始私钥文本。清除网站数据或选择“Forget this device”会删除浏览器密钥，可以用离线身份文件重新导入。

## 3. PPT 与会话

浏览器使用 UTC 时间生成排序后的 PPT Data：

```text
CertFor=Self;EndTime=<UTC>;SignTime=<UTC>;
```

私钥只对该 Data 串执行 Ed25519 签名。PPT 有效期为 15 分钟，只在登录调用期间存在于内存，不写入浏览器存储。`LoginWithPPT` 成功后，LifeDrive 要求：

```text
登录返回 Uid == 身份文件 uid == GetVar(sid, "userid")
```

任一值不一致即登出并拒绝访问。浏览器只把 SID、UID、设备标签和公开名称写入 `sessionStorage`。SID 到期后，已配对设备自动签发新 PPT 并重新登录。

## 4. 弥媒权限

每个设备使用不同 key UID。安装程序用应用发布者或节点身份创建固定 Drive 弥媒，并把同一完整权限值分别授予获准设备：

```text
MMCreate(authorSID, appMID, "lifedrive.app-drive/v1", "lifeDrive", 1, 0x07276704)
MMSetRight(authorSID, driveMID, deviceUID, 0x07276704)
```

MApp 每次请求继续用浏览器 SID 对 Drive 执行 `MMOpen`；读取检查 `last`，修改检查 `cur`。之后再通过同一 SID 读取 `userid`。因此 PPT 登录只替换登录入口，不削弱既有的原生弥媒权限边界。

所有设备共享一个稳定的 `owner-profile` 弥媒。用户资料不再由设备 UID 派生，所以增加、遗失或轮换设备密钥不会创建新的所有者资料。

## 5. 增加与撤销设备

```bash
npx --yes @inoku/lifedrive --add-device "Alice's iPhone"
npx --yes @inoku/lifedrive --list-devices
npx --yes @inoku/lifedrive --revoke-device <device-uid>
```

增加设备会生成独立身份文件与独立原生授权，不复制主设备密钥。撤销操作至少要求仍有另一台有效设备，并通过 `MMSetRight(..., 0)` 移除目标 UID 的 Drive 与共享 owner-profile 权限。身份文件、浏览器密钥和 SID 都按 App MID 隔离，不能误用于同一节点上的另一套 LifeDrive。

## 6. 恢复边界

- 浏览器 SID 丢失：设备自动重新签发 PPT。
- 浏览器网站数据丢失：重新导入该设备的离线身份文件。
- 设备与身份文件同时丢失：在物理 Leither 节点上新增替代设备，再撤销旧 UID。
- 发布者或节点密钥只用于应用发布和物理节点恢复，不作为日常浏览器身份。

PPT 是短期 bearer 凭证，不绑定特定节点；生产访问必须使用 HTTPS/WSS，并保持短有效期。Leither 的认证资料仍是节点本地状态，跨节点认证资料同步不属于当前承诺范围。
