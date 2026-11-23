# LifeAlbum Documents / LifeAlbum 文档

This directory contains product designs, implementation guides, release runbooks
and dated verification records. Current status and historical evidence are indexed separately.
本目录包含产品设计、实现指南、发布流程和按日期归档的验证记录。

## Start here: current implementation

- [October 7 pairing and installer release](LIFEDRIVE_STATUS.md#pairing-and-installer-release--2026-10-07) — Published 0.7.69, visible QR codes, local account reconnect, the first-use Files guide, and user-confirmed Pixel 10a pairing.

- [Use your own domain for iPhone photo backup](LIFEDRIVE_OWN_DOMAIN_PHOTO_BACKUP.md) — Owner DNS, one-command Linux HTTPS setup, renewal and address changes. Implemented in source; installer release pending.

- [Photo-change upload follow-up](LIFEDRIVE_PHOTO_UPLOAD_FOLLOWUP.md) — MiniPC HTTPS and cPhone build 42 are configured; a real iOS background upload succeeded on September 26. App Store rollout, broader device validation and automatic enrollment for other nodes remain open.

- [LePan store naming and setup](LEPAN_STORE_SETUP.md) — Exact app names by store and language, pricing, public support links and reviewer setup.

- [Hybrid storage](LIFEDRIVE_HYBRID_STORAGE.md) — Current household implementation: one database catalog row per object plus immutable CIDs, per-request transactions with batched backups, and measured Leither costs. Implemented and tested locally; not yet deployed.

- [User manual](LIFEDRIVE_USER_MANUAL.md) — Installing and upgrading LifeDrive on a node, users and devices, recovering a lost identity, and Leither storage maintenance and GC scheduling.

- [LifeDrive implementation and staging status](LIFEDRIVE_STATUS.md) — Latest verified development build, published-installer boundary and remaining acceptance.
- [iOS client guide](../apps/lifedrive-ios/README.md) — Current Files behavior, Settings, device naming, video covers and builds.
- [Identity-service guide](../apps/lifedrive-identity/README.md) — Native request handling, enrollment, authorization, quota and shared posters.
- [Installer release runbook](LIFEDRIVE_NPM_INSTALLER_RELEASE.md) — Publishing and verifying an installable upgrade; separate from direct MiniPC staging.

## English: product and architecture

- [Leither documentation](https://github.com/cfa532/Leither/blob/main/cfa532-docs/README.md) — Canonical, independently maintained technical reference in the Leither fork, source-document index and upstream-sync procedure. Leither/MiMei references and integration evidence are maintained there; old local paths are relocation notices.
- [LifeDrive Design](LIFEDRIVE_DESIGN.md) — Original file-tree design; household storage is superseded by Hybrid Storage.
- [Household Users and Mobile Setup](LIFEDRIVE_HOUSEHOLD_USERS.md) — Multi-user architecture, personal drives, mobile enrollment and device authority; verification boundaries are tracked in current status.
- [LifeDrive Phase I](LIFEDRIVE_PHASE1.md) — Fundamental functions and the Vue, Swift/UIKit, and Kotlin client contract.
- [LifeDrive Functional Requirements](LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md) — Numbered Phase I behavior, priority, acceptance rules, and release scenarios.
- [Reaching a Household Node](LIFEDRIVE_REACHING_A_NODE.md) — Client discovery and routing, remote shared-drive design with iOS 5G verification, browser constraints, and the measured cost of the wrong route.
- [LifeDrive Server Application](LIFEDRIVE_SERVER_APP.md) — Dependency-free flat Go MApp interpreted by Leither, File-type MiMei API boundary, transfer workflow, internal metadata, and server milestones.
- [LifeDrive npm Installer Release Runbook](LIFEDRIVE_NPM_INSTALLER_RELEASE.md) — Building, publishing, verifying, and recovering the public `@inoku/lepan` installer release.
- [After a release: nodes, direct APK and store submissions](LEPAN_AFTER_RELEASE_RUNBOOK.md) — Upgrading minipc and gen8, publishing the direct Android APK, and submitting to Google Play and the Apple App Store.
- [LePan 0.7.76 deployment — October 19, 2026](LEPAN_DEPLOYMENT_2026-10-19.md) — Verified installer release, shared-app activation, node-service checks, and gen8 offline recovery.
- [LifeDrive UI Specification](LIFEDRIVE_UI_SPEC.md) — Information architecture, screen behavior, native platform patterns, states, and wording.
- [Inoku / LifeDrive Visual Design](LIFEDRIVE_VISUAL_DESIGN.md) — Brand architecture, color, typography, layout, components, status semantics, and accessibility.
- [LifeDrive Data Model](LIFEDRIVE_DATA_MODEL.md) — Original tree model and compatibility context; see Hybrid Storage for the household catalog.
- [LifeDrive Owner Security](LIFEDRIVE_INTERIM_SECURITY.md) — Native local-owner login, SID and MiMei-right enforcement, retained-node recovery, and deferred device/delegation design.
- [General Design](GENERAL_DESIGN.md) — Product vision, layered architecture, personal AI strategy, implementation stages, and development priorities.
- [Simple Business Plan](BUSINESS_PLAN.md) — Customers, product tiers, revenue model, go-to-market plan, costs, risks, milestones, and metrics.
- [Detailed Layered Design](LAYERED_DESIGN.md) — Extended architecture, implementation detail, safeguards, and open decisions.

## Specialized designs

- [QR login and browser pairing](LIFEDRIVE_QR_LOGIN.md)
- [WeChat integration discovery](LIFEDRIVE_WECHAT_SYNC.md) — Closed: physical-storage requirement and rejected LifeDrive locations; WeChat-specific feature removed.
- [REA assessment for LePan WeChat backup](LEPAN_WECHAT_REA_MEMO_2026-11-02.md) — Desktop key-extraction research, existing prototype findings, and current verification gaps.
- [Pending deliveries](LIFEDRIVE_PENDING_DELIVERIES.md)
- [Account and Tweet binding](LIFEDRIVE_ACCOUNT_AND_TWEET_BINDING.md)
- [Universal application and HTTPS](LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md)
- [Backup storage plan](LIFEDRIVE_BACKUP_STORAGE_PLAN.md) — Batched and policy-driven backup commits, one backup MiMei per device under a user MiMei, and requests to the Leither team.
- [Backup rolls](LIFEDRIVE_BACKUP_ROLLS.md) — Historical design, briefly on minipc; removed in favour of hybrid storage.
- [Node-ID gateway](LIFEDRIVE_NODE_ID_GATEWAY.md) — Gateway service design; current direct-client routing is covered by Reaching a Household Node.

## Dated implementation and verification records

These retain the behavior and results observed at each stage. An old process ID,
About/profile test or installation statement is not the current deployment status.

- [September 10 release verification](LIFEDRIVE_RELEASE_2026-09-10.md) — Published 0.7.22 installer, refreshed hosted web app, MiniPC deployment, and remaining cache/workflow caveats.
- [September 9 session](LIFEDRIVE_SESSION_2026-09-09.md) — Native operations, quota/usage, file operations and Settings follow-ups.
- [September 9 Settings verification](LIFEDRIVE_IOS_SETTINGS_VERIFICATION_2026-09-09.md) — Original editor failures and later label/device-name changes, with tested boundaries.
- [September 9 video-poster verification](LIFEDRIVE_VIDEO_POSTERS_2026-09-09.md) — Shared cache, byte counts and format fixtures.
- [September 8 session and release](LIFEDRIVE_SESSION_2026-09-08.md) — Household setup, pairing and 0.7.21 release history.

## 中文

- [Leither 文档中心](https://github.com/cfa532/Leither/blob/main/cfa532-docs/README.md)——通用参考文档统一在 Leither fork 中独立维护；本仓库旧路径仅保留迁移提示。
- [LifeDrive 云盘设计](zh-CN/LIFEDRIVE_DESIGN.md)——只使用文件型弥媒、JSON 对象和目录关系的独立云盘设计。
- [LifeDrive 第一阶段](zh-CN/LIFEDRIVE_PHASE1.md)——基础功能以及 Vue、Swift/UIKit、Kotlin 三端客户端合约。
- [LifeDrive 功能需求](zh-CN/LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md)——带编号的第一阶段行为、优先级、验收规则和发布场景。
- [LifeDrive UI 规范](zh-CN/LIFEDRIVE_UI_SPEC.md)——信息架构、页面行为、三端原生模式、状态和界面文案。
- [LifeDrive 数据模型](zh-CN/LIFEDRIVE_DATA_MODEL.md)——文件型弥媒规范目录树、JSON 对象、加密信封、提交、回收站和同步。
- [总体设计](zh-CN/GENERAL_DESIGN.md)——产品愿景、分层架构、个人 AI 策略、实施阶段与开发重点。
- [简要商业计划](zh-CN/BUSINESS_PLAN.md)——客户、产品层级、收入模式、市场进入计划、成本、风险、里程碑与指标。

## Recommended reading order / 建议阅读顺序

1. General Design / 总体设计
2. Leither and MiMei Technical Foundation / Leither 与弥媒技术基础
3. LifeDrive Design / LifeDrive 云盘设计
4. LifeDrive Phase I / LifeDrive 第一阶段
5. LifeDrive Server Application
6. LifeDrive npm Installer Release Runbook when preparing a public installer release
7. Functional Requirements, UI Specification, Visual Design, and Data Model / 功能需求、UI 规范、视觉设计和数据模型
8. LifeDrive Interim Security
9. Simple Business Plan / 简要商业计划
10. Detailed Layered Design when deeper LifeAlbum discussion is needed / 需要深入讨论 LifeAlbum 时再阅读详细分层设计

## Document status / 文档状态

Product documents capture the agreed direction and Phase I contract; they are
not blanket claims that every target is implemented. Component guides describe
current source behavior, the status page records the deployment boundary, and
dated records preserve verification evidence. Pricing, schedules, security review,
exact API schemas, model selection and legal structures still require validation.

这些文档记录已经形成共识的方向和第一阶段产品合约。定价、时间安排、安全审查、精确 API Schema、模型选型和法律结构仍需在正式承诺前完成验证。

New detailed design documents are maintained in English unless a Chinese translation is requested. Existing Chinese partner translations may therefore lag later technical decisions; the English detailed documents are authoritative.

- [Files and Backups storage separation](LIFEDRIVE_STORAGE_AREAS.md) — separate private containers, client routing and test deployment.
