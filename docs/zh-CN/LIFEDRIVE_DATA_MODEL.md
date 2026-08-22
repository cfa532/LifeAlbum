# LifeDrive 第一阶段：文件型弥媒数据模型

**状态：** 第一阶段规范性存储合约  
**权威数据：** 已提交的文件型弥媒内容  
**表达方式：** 目录表达关系，JSON 文件描述对象  
**不采用：** 数据库型弥媒和权威性的客户端数据库

## 1. 目的

本文定义 LifeDrive 服务端、Web、iOS 和 Android 共同使用的持久化格式，使云盘不依赖某一种应用数据库也能迁移、检查和恢复。

已提交的文件型弥媒目录树是唯一事实来源。IndexedDB、SQLite、缩略图、搜索索引和传输日志都只是可丢弃的投影或工作状态，必须能够从已提交文件重新构建。

## 2. 设计规则

1. 权威云盘数据只使用文件型弥媒。
2. 每个逻辑对象都有一个 `object.json`。
3. 父子关系由目录嵌套表达。
4. 物理目录名使用不透明稳定 ID；用户看到的名称属于元数据。
5. 载荷和私有元数据进入弥媒前完成加密。
6. 未完成上传暂存在弥媒目录树之外。
7. 一次成功的弥媒 `backup` 是原子提交边界。
8. `publish` 和服务节点复制是提交后的独立状态。
9. 历史版本不可修改；恢复会产生一个新的提交版本。
10. JSON 允许未知字段，使新旧客户端具备向前兼容能力。

## 3. 规范目录结构

```text
/
├── drive.json
├── root/
│   ├── object.json
│   └── children/
│       └── <不透明对象ID>/
│           ├── object.json
│           ├── payload.bin                 # 仅文件对象
│           ├── derivatives/                # 可选、可重建
│           │   └── <衍生物ID>/
│           │       ├── object.json
│           │       └── payload.bin
│           └── children/                   # 仅文件夹对象
│               └── <不透明对象ID>/
└── .system/
    ├── schema/schema.json
    ├── policies/<策略ID>.json
    ├── operations/<补零序号>-<操作ID>.json
    ├── tombstones/<对象ID>.json
    ├── trash/<对象ID>/                 # 保留完整对象或子树
    ├── devices/<设备ID>.json
    └── imports/<导入ID>.json
```

`root` 是唯一云盘根目录，其固定逻辑对象 ID 记录在 `drive.json` 中。根目录之外的每个对象只能出现在一个父目录的 `children` 下。移动对象会改变物理父路径，但不会改变对象 ID。

`.system` 是保留目录，普通文件操作不能创建、改名、移动或删除它。系统 JSON 默认也属于私有数据，可以采用与 `object.json` 相同的加密信封。

## 4. 对象和标识符规则

### 4.1 标识符

ID 随机生成、永久不变，并且不包含文件名、内容或时间信息。随机部分至少使用密码学安全随机源产生的 128 位数据，再以小写 Crockford Base32 编码。

| 实体 | 前缀 |
|---|---|
| 云盘 | `drv_` |
| 文件夹 | `fld_` |
| 文件 | `fil_` |
| 操作 | `op_` |
| 上传 | `upl_` |
| 设备 | `dev_` |
| 策略 | `pol_` |
| 导入 | `imp_` |
| 衍生物 | `der_` |

前缀只用于诊断，唯一性来自随机部分。对象即使被彻底清除，其 ID 也不能重复使用。

### 4.2 显示名称

提交前把显示名称规范化为 Unicode NFC，并满足：

- 规范化后为 1 至 255 个 UTF-8 字节；
- 不包含 `/`、NUL 或 Unicode 控制字符；
- 不等于 `.` 或 `..`；
- 云盘根目录不能使用 `.system` 等保留名称；
- 在 Unicode 大小写折叠后，与所有有效同级对象保持唯一。

大小写折叠后的唯一性避免不同平台产生歧义。冲突后缀放在扩展名前，例如 `照片（冲突 2026-08-21）.jpg`。

## 5. JSON 约定

- 使用无 BOM 的 UTF-8；
- 顶层为 JSON 对象，不允许注释和尾随逗号；
- 时间使用 UTC、RFC 3339 和毫秒精度；
- 字节数和分块序号使用十进制整数；
- Schema 标识形如 `lifedrive.file/v1`；
- 读取者忽略不认识的字段，写入者应尽量保留未知字段；
- 应用扩展统一放入 `extensions`，键使用反向域名。

为便于阅读，下列例子展示解密后的逻辑元数据。实际存储时，私有元数据通常放入第 7 节的加密信封。

## 6. 核心 JSON 对象

### 6.1 云盘描述：`drive.json`

```json
{
  "schema": "lifedrive.drive/v1",
  "drive_id": "drv_7m4...",
  "mimei_mid": "<弥媒mid>",
  "owner_identity": "<Leither所有者身份>",
  "root_object_id": "fld_root",
  "created_at": "2026-08-21T08:30:00.000Z",
  "operation_sequence": 0,
  "encryption_profile": "lifedrive-private-v1",
  "replica_policy_id": "pol_4fs...",
  "features": {
    "trash": true,
    "derivatives": true,
    "operation_log": true
  },
  "extensions": {}
}
```

`mimei_mid` 把逻辑云盘与文件型弥媒绑定。实际打开的弥媒 `mid` 与记录不一致时，客户端必须拒绝继续操作。

### 6.2 文件夹对象

```json
{
  "schema": "lifedrive.folder/v1",
  "object_id": "fld_2k9...",
  "kind": "folder",
  "display_name": "家庭",
  "created_at": "2026-08-21T08:35:00.000Z",
  "modified_at": "2026-08-21T08:35:00.000Z",
  "created_by_device": "dev_9cx...",
  "policy_id": "pol_4fs...",
  "extensions": {}
}
```

### 6.3 文件对象

```json
{
  "schema": "lifedrive.file/v1",
  "object_id": "fil_8q1...",
  "kind": "file",
  "display_name": "生日.jpg",
  "media_type": "image/jpeg",
  "plaintext_size": 4821931,
  "created_at": "2026-08-21T08:40:00.000Z",
  "modified_at": "2026-08-21T08:40:00.000Z",
  "created_by_device": "dev_9cx...",
  "policy_id": "pol_4fs...",
  "payload": {
    "format": "lifedrive-chunked-aead/v1",
    "path": "payload.bin",
    "chunk_plaintext_size": 8388608,
    "chunk_count": 1,
    "ciphertext_sha256": "<十六进制摘要>",
    "wrapped_key": {
      "profile": "lifedrive-key-envelope/v1",
      "key_id": "<云盘密钥ID>",
      "value": "<Base64封装文件密钥>"
    }
  },
  "provenance": {
    "source": "ios-photo-picker",
    "original_modified_at": "2026-08-20T12:10:02.000Z"
  },
  "extensions": {}
}
```

媒体类型只作提示，预览时不能把它当作可信的可执行内容类型。

### 6.4 副本策略

```json
{
  "schema": "lifedrive.replica-policy/v1",
  "policy_id": "pol_4fs...",
  "minimum_approved_providers": 2,
  "publish_after_commit": true,
  "created_at": "2026-08-21T08:30:00.000Z",
  "updated_at": "2026-08-21T08:30:00.000Z"
}
```

策略只描述期望的保护水平，不能把“已经发出复制请求”表述为“复制已经完成”。

### 6.5 操作记录

```json
{
  "schema": "lifedrive.operation/v1",
  "operation_id": "op_5dg...",
  "type": "move",
  "actor_identity": "<Leither所有者身份>",
  "device_id": "dev_9cx...",
  "idempotency_key": "<客户端生成的唯一键>",
  "sequence": 42,
  "base_version": "<提交前弥媒版本>",
  "targets": ["fil_8q1..."],
  "from_parent_id": "fld_2k9...",
  "to_parent_id": "fld_4aa...",
  "requested_at": "2026-08-21T08:45:00.000Z",
  "prepared_at": "2026-08-21T08:45:01.000Z"
}
```

操作记录是不可修改的审计和同步事实。单一写节点在备份前递增 `drive.json.operation_sequence`，并把新值分配给 `sequence`。记录出现在备份所得快照中，就表示它已经提交。结果弥媒版本由 `MutationResult` 返回，并可在弥媒之外建立索引；记录本身不保存结果版本，因为备份完成前该版本尚不存在。权威顺序来自 `sequence` 和弥媒历史，而不是设备时钟。

### 6.6 墓碑记录

```json
{
  "schema": "lifedrive.tombstone/v1",
  "object_id": "fil_8q1...",
  "kind": "file",
  "display_name": "生日.jpg",
  "original_parent_id": "fld_2k9...",
  "deleted_at": "2026-08-21T09:00:00.000Z",
  "deleted_by_device": "dev_9cx...",
  "delete_operation_id": "op_7zm...",
  "stored_path": ".system/trash/fil_8q1...",
  "purge_after": "2026-09-20T09:00:00.000Z",
  "state": "trashed"
}
```

移入回收站时，在同一次提交中把完整对象目录或文件夹子树移动到 `.system/trash/<对象ID>`，并创建墓碑。恢复会把保留子树移动到原父目录或用户选择的父目录。彻底清除会在新提交中删除保留子树、把墓碑标为 `purged`，并释放符合条件的内容引用；弥媒历史版本仍可能按节点策略保留数据块。

### 6.7 设备记录

```json
{
  "schema": "lifedrive.device/v1",
  "device_id": "dev_9cx...",
  "display_name": "Alice 的 iPhone",
  "platform": "ios",
  "public_key": "<Base64公钥>",
  "authorized_at": "2026-08-21T08:32:00.000Z",
  "last_seen_at": "2026-08-21T09:02:00.000Z",
  "state": "authorized"
}
```

撤销设备需要新提交，同时使该设备的活动会话失效，并拒绝它后续发出的请求。密钥轮换和重新封装规则由单独的安全实现规范定义。

### 6.8 衍生物对象

```json
{
  "schema": "lifedrive.derivative/v1",
  "derivative_id": "der_3pn...",
  "source_object_id": "fil_8q1...",
  "purpose": "thumbnail",
  "media_type": "image/jpeg",
  "generator": "lifedrive-ios/1.0",
  "source_ciphertext_sha256": "<十六进制摘要>",
  "payload": {
    "format": "lifedrive-chunked-aead/v1",
    "path": "payload.bin",
    "plaintext_size": 48210
  },
  "rebuildable": true
}
```

衍生物不能成为用户内容的唯一副本，并且可以删除后重新生成。

### 6.9 导入记录

```json
{
  "schema": "lifedrive.import/v1",
  "import_id": "imp_6vr...",
  "device_id": "dev_9cx...",
  "source": "web-file-picker",
  "destination_parent_id": "fld_2k9...",
  "created_object_ids": ["fil_8q1..."],
  "requested_at": "2026-08-21T08:39:00.000Z",
  "completed_at": "2026-08-21T08:40:01.000Z"
}
```

导入记录为一次批量导入保存共同来源，但不能替代逐对象操作记录或传输会话状态。

### 6.10 Schema 注册表

`.system/schema/schema.json` 声明当前快照必需的存储配置：

```json
{
  "schema": "lifedrive.schema-registry/v1",
  "minimum_reader": "1.0.0",
  "minimum_writer": "1.0.0",
  "required_schemas": [
    "lifedrive.drive/v1",
    "lifedrive.folder/v1",
    "lifedrive.file/v1",
    "lifedrive.envelope/v1"
  ],
  "payload_format": "lifedrive-chunked-aead/v1"
}
```

它只声明兼容性，不是可执行 Schema，也不是关系权威来源。

## 7. 私有元数据加密信封

不透明目录 ID 可以隐藏路径名称，但明文 `object.json` 仍会泄露元数据。私有默认模式把逻辑 JSON 放入经过认证加密的 JSON 信封：

```json
{
  "schema": "lifedrive.envelope/v1",
  "object_id": "fil_8q1...",
  "kind": "file",
  "algorithm": "AES-256-GCM",
  "key_id": "<云盘元数据密钥ID>",
  "nonce": "<Base64编码的96位随机数>",
  "ciphertext": "<Base64编码的加密逻辑JSON>",
  "aad_profile": "lifedrive-object-aad/v1"
}
```

明文只保留路由所需的最少信息：Schema、稳定 ID、对象类型和加密参数。显示名称、时间、媒体类型等私有信息全部放入 `ciphertext`。云盘描述使用 `drive_id` 作为信封对象 ID，类型为 `drive`；系统记录使用各自稳定记录 ID，包含私有信息时也采用相同方式。

准确的密钥层次和恢复仪式必须在实现前接受专项安全审查。恢复密钥绝不能以明文上传。

## 8. 载荷加密与完整性基线

第一阶段互操作基线为：

- 每个文件生成独立的随机 256 位数据密钥；
- 使用 Web Crypto、Apple CryptoKit 和 Android 密码学 API 均支持的 AES-256-GCM；
- 明文按 8 MiB 分块，最后一块除外；
- 每块使用不重复的 96 位随机数，由随机文件前缀和分块序号安全构造；
- 附加认证数据包含格式版本、对象 ID、分块序号和明文长度；
- 存储完整密文的 SHA-256，用于传输和存储校验；
- 元数据只保存封装后的文件密钥，不提交原始数据密钥。

编码前必须固定字节序、分块头、随机数构造和认证标签位置，并为三端提供相同的密码学测试向量。可使用带密钥的明文指纹支持本地查重；不存储全局明文哈希，以免暴露不同用户拥有相同内容。

加密不能隐藏所有存储特征。第一阶段接受对象数量、目录深度、密文大小和变更时间的大致泄露；填充和隐私访问模式属于后续工作。

## 9. 上传和提交事务

1. 客户端提交目标目录、名称、大小、基础版本和幂等键，请求上传会话。
2. 服务在弥媒之外分配 Leither 临时文件，返回 `upload_id`、分块参数和过期时间。
3. 客户端加密并上传分块；服务在可丢弃会话状态中记录已接收范围。
4. 服务验证认证分块和最终密文摘要。
5. 服务在 `cur` 中创建不透明对象目录、`object.json`、`payload.bin` 和操作记录。
6. 服务确认请求的基础版本仍是当前权威版本。
7. 服务只调用一次弥媒 `backup`；只有成功后对象才是已提交对象。
8. 随后可以发布并请求服务节点复制；界面独立显示保护状态。
9. 成功、取消或过期后清理临时数据。

中断上传绝不能显示为已提交子项。同一幂等键重试时，应返回已有结果或恢复同一会话，不能创建重复对象。

## 10. 变更、版本和并发

只有 LifeDrive 服务可以修改弥媒 `cur`，客户端通过共享 API 提交操作意图。

每次变更包含：

- `base_version`：客户端看到的已提交版本；
- `idempotency_key`：同一次用户操作重试时保持不变；
- `device_id` 和通过认证的操作人。

基础版本为当前版本时，服务验证约束、修改 `cur`、写入操作记录并创建一次备份。基础版本过旧时，返回包含当前版本和受影响对象的结构化冲突，绝不静默覆盖较新的修改。

第一阶段只有一个权威写节点。获批服务节点承担读取或保护副本，不作为并行写入者，从而避免分布式目录合并。

## 11. 同步合约

客户端保存最后观察到的提交版本。变更响应包含该版本之后有序的操作记录和最新版本。如果操作窗口已经不可用或校验失败，客户端丢弃本地投影并重新遍历已提交目录树。

共享 API 至少需要以下数据对象：

| DTO | 必要用途 |
|---|---|
| `ObjectSummary` | ID、类型、显示名称、大小、媒体类型、修改时间、状态和版本 |
| `ListChildrenResponse` | 父 ID、有序子项、当前版本和分页游标 |
| `MutationResult` | 操作 ID、结果版本、受影响 ID 和保护状态 |
| `UploadSession` | 上传 ID、分块大小、已接收范围、过期时间和状态 |
| `TransferStatus` | 传输 ID、方向、字节数、阶段、可否重试和错误 |
| `ChangeSet` | 起止版本、有序操作和继续游标 |
| `DriveHealth` | 节点、提交、发布、服务节点、容量和最近错误状态 |

实现时从一份带版本的定义生成协议 Schema。各平台内部模型可以不同，但字段含义不能变化。

## 12. 对象状态机

```text
上传：暂存 -> 上传中 -> 校验中 -> 提交中 -> 已提交
             |          |          |
             +------ 失败/取消/过期

对象：有效 -> 回收站 -> 有效          （恢复）
              |
              +-----> 已清除          （新提交；ID 不复用）

保护：已提交 -> 已发布 -> 等待服务节点 -> 已保护
         |          |              |
         +------- 降级/错误 <-------+
```

只有“已提交”上传状态会创建有效对象。“已保护”表示已经观察到配置的服务节点策略得到满足，而不是刚刚发出请求。

## 13. 结构约束

不满足下列任一条件时必须拒绝提交：

- 只有一个云盘根目录，并与 `drive.json` 一致；
- 每个有效的非根对象只有一个有效父目录，每个回收站对象只有一个保留根；
- 除规定的 `root` 例外之外，物理对象目录名等于对象 ID；
- 文件夹不能成为自己的祖先；
- 同级显示名称按规范化规则保持跨平台唯一；
- 文件有且只有一个有效 `payload.bin`，文件夹没有权威载荷；
- JSON 的 Schema、ID、类型与位置和加密信封一致；
- 被引用的策略和设备存在，或明确标为外部/旧版本；
- 墓碑指向真实的已移除对象或保留的历史引用；
- 有效对象不能进入 `.system` 保留路径；回收站保留对象只能位于 `.system/trash`；
- 密文大小、分块数量、认证标签和摘要一致；
- 操作记录描述本次提交的全部可见变更。

这些验证在备份前执行。定期只读完整性扫描可以报告损坏，但不能自动改写历史。

## 14. Schema 演进与迁移

Schema 名称包含主版本。增加可选字段不改变主版本；破坏语义或存储格式的变更使用新版本，例如 `lifedrive.file/v2`。

迁移过程：

1. 只读打开保留版本；
2. 复制并转换到工作态 `cur`；
3. 校验完整目录树；
4. 创建新备份和迁移操作记录；
5. 不修改任何已有弥媒历史版本。

客户端无法安全解释更新的必需 Schema 时，只读打开云盘并说明需要升级。

## 15. 本地缓存和离线副本

Web IndexedDB 和移动端 SQLite 可以保存对象摘要、搜索词、传输断点和已观察版本。移动离线文件可以保存加密载荷和受平台保护的本地密钥引用。这些存储：

- 只属于当前设备，不作为权威内容同步；
- 可以删除并重建；
- 必须使用平台能力加密或保护；
- 退出登录时按用户的离线保留选择清理；
- 不能让本地记录覆盖已提交弥媒数据。

## 16. 导出和可迁移性

逻辑导出会重建可读文件夹名称，并把选定载荷解密到用户控制的位置。完整元数据清单记录对象 ID、层级、时间、媒体类型和来源版本。除非用户单独执行受保护的恢复密钥导出，否则清单不包含原始密钥。

管理员原始导出可以保留加密弥媒目录树用于灾难恢复。界面必须把它与普通可读文件导出明确区分。

## 17. 数据模型验收标准

满足以下条件后，合约才可进入实现：

1. Web、iOS、Android 能解析同一份样例目录树；
2. 三端根据公开测试向量生成字节完全兼容的加密分块；
3. 改名和移动保留对象 ID，复制生成新 ID；
4. 上传失败不留下已提交子项；
5. 幂等变更重复执行只产生一个逻辑结果；
6. 过旧基础版本返回冲突且不覆盖数据；
7. 回收站和恢复保留对象身份与层级；
8. 无缓存客户端可以从弥媒重建相同对象图；
9. Schema 校验能发现循环、同级重名、载荷缺失和信封错误；
10. 提交、发布和服务节点保护可以分别观察。
