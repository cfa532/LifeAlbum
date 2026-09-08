# LifeAlbum Documents / LifeAlbum 文档

This directory contains the current partner-level product and business documents.  
本目录包含当前面向合作伙伴的产品与商业文档。

## English

- [Leither and MiMei Technical Foundation](LEITHER_AND_MIMEI.md) — Verified system model, File-type MiMei, versions, references, distribution, identity, and API boundaries.
- [LifeDrive Design](LIFEDRIVE_DESIGN.md) — Independent cloud drive using only File-type MiMei, JSON objects, and directory-based relationships.
- [Household Users and Mobile Setup](LIFEDRIVE_HOUSEHOLD_USERS.md) — Multi-user node design, personal drives, identity files, mobile enrollment, and device management; feature-branch implementation awaiting runtime validation.
- [LifeDrive Phase I](LIFEDRIVE_PHASE1.md) — Fundamental functions and the Vue, Swift/UIKit, and Kotlin client contract.
- [LifeDrive Functional Requirements](LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md) — Numbered Phase I behavior, priority, acceptance rules, and release scenarios.
- [Reaching a Household Node](LIFEDRIVE_REACHING_A_NODE.md) — How each client finds its node and by which address, what a browser may not do, and the measured cost of the wrong route.
- [LifeDrive Server Application](LIFEDRIVE_SERVER_APP.md) — Dependency-free flat Go MApp interpreted by Leither, File-type MiMei API boundary, transfer workflow, internal metadata, and server milestones.
- [LifeDrive npm Installer Release Runbook](LIFEDRIVE_NPM_INSTALLER_RELEASE.md) — Building, publishing, verifying, and recovering the public `@inoku/lifedrive` installer release.
- [LifeDrive UI Specification](LIFEDRIVE_UI_SPEC.md) — Information architecture, screen behavior, native platform patterns, states, and wording.
- [Inoku / LifeDrive Visual Design](LIFEDRIVE_VISUAL_DESIGN.md) — Brand architecture, color, typography, layout, components, status semantics, and accessibility.
- [LifeDrive Data Model](LIFEDRIVE_DATA_MODEL.md) — Canonical File-type MiMei tree, JSON objects, encryption envelopes, commits, trash, and synchronization.
- [LifeDrive Owner Security](LIFEDRIVE_INTERIM_SECURITY.md) — Native local-owner login, SID and MiMei-right enforcement, retained-node recovery, and deferred device/delegation design.
- [General Design](GENERAL_DESIGN.md) — Product vision, layered architecture, personal AI strategy, implementation stages, and development priorities.
- [Simple Business Plan](BUSINESS_PLAN.md) — Customers, product tiers, revenue model, go-to-market plan, costs, risks, milestones, and metrics.
- [Detailed Layered Design](LAYERED_DESIGN.md) — Extended architecture, implementation detail, safeguards, and open decisions.

## 中文

- [Leither 与弥媒技术基础](zh-CN/LEITHER_AND_MIMEI.md)——经过核对的系统模型、文件型弥媒、版本、引用、分发、身份和 API 边界。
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

These documents capture the agreed direction and Phase I product contract. Pricing, schedules, security review, exact API schemas, model selection, and legal structures remain to be validated before commitment.

这些文档记录已经形成共识的方向和第一阶段产品合约。定价、时间安排、安全审查、精确 API Schema、模型选型和法律结构仍需在正式承诺前完成验证。

New detailed design documents are maintained in English unless a Chinese translation is requested. Existing Chinese partner translations may therefore lag later technical decisions; the English detailed documents are authoritative.
