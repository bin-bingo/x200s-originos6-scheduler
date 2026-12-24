# 天玑 9400+ · vivo X200s · OriginOS 6 调度模块

**v2.4.1.2 安全回退维护版（当前推荐）** · KernelSU / APatch / Magisk 模块 · Android 16 / OriginOS 6

> v2.4.2 的 native backend 线已暂停推荐。当前的推荐版本是 **v2.4.1.2**（v2.4.1 调度 + safe-r3 安全回退层），见下文「v2.4.1.2 安全回退维护版」一节与 [11 发布说明](11_天玑9400+_X200s_OriginOS6_v2.4.1.2_安全回退维护发布说明.md)。

**v2.4.2 GitHub 发布版（历史）** · KernelSU / APatch / Magisk 模块 · Android 16 / OriginOS 6

这是针对 vivo X200s（联发科天玑 9400+，OriginOS 6）的本地调度模块发布页。本仓库只保留**模块主体**和**说明文档**；构建脚本、校验脚本、测试、日志和过程文件只留在本地开发工作区。

> 个人设备适配项目，非 vivo / MediaTek 官方项目。安装需要 KernelSU、APatch 或 Magisk，会改写系统调度参数；先读完整报告再动手。

## 仓库内容

```text
.
├── README.md
├── 天玑9400+_X200s_OriginOS6_v2.4.2_小目丁衤当二改.zip   # 最终安装包
├── 09_天玑9400+_X200s_OriginOS6_v2.4.2_升级开发报告.md    # ← 先读
├── 08_X200s_v2.4.2_升级方案_定稿.md
├── 07_X200s_v2.4.2_升级方案设计.md
├── 05_..._v2.4.1_完整项目开发报告.md                      # 上一版
├── 05_..._v2.4_功能设计报告.md
├── 04_..._WebUI流式数据重构方案.md
├── 02 / 03 / 06 / 01 ... .md                             # 历史方案与核验记录
└── _work/v24/module/                                     # 模块主体源码（与安装包同源）
    ├── module.prop  service.sh  common.sh  customize.sh ...
    ├── bin/      # webapi.sh, state-snapshot.sh, metrics.sh, app-config.sh ...
    ├── bin/v242/ # v2.4.2 native backend / governor / 规则 / 退出托管
    ├── config/   # v242.conf, governor.conf, user-rules.json, app-rules.tsv
    ├── tools/    # v2.4.2 WebUI 写操作与校验工具（运行所需）
    ├── webroot/  # state-client.js, api.js, app.js, chart.js, index.html, app.css
    └── pack/     # 策略数据（含 profile.v242.tsv）
```

**先读：** [09_天玑9400+_X200s_OriginOS6_v2.4.2_升级开发报告.md](09_天玑9400+_X200s_OriginOS6_v2.4.2_升级开发报告.md) → [08_X200s_v2.4.2_升级方案_定稿.md](08_X200s_v2.4.2_升级方案_定稿.md) → [07_X200s_v2.4.2_升级方案设计.md](07_X200s_v2.4.2_升级方案设计.md)。

完整报告包含：v2.4.2 的 F1–F5 实现要点、变更文件、host/WSL 测试记录、真机实测与修复轮、未验证项。

## 功能速览

- **五档调度**：`powersave`、`balance`、`performance`、`fast`，兼容隐藏模式 `pedestal`；覆盖 CPU / GPU / DDR / EAS / 线程亲和 / cpuset。
- **v2.4.2 — native backend**：默认由本地预设解释器读取 `pack/profile.v242.tsv` 并写入节点，不再依赖 Scene；`BACKEND=scene` 保留为兼容回滚路线。
- **v2.4.2 — 温控 governor**：只降不升的 ceiling 安全层（L1→performance、L2→balance、L3→powersave）。
- **v2.4.2 — 退出托管（F3）**：一键释放并写回原厂窗口，`config/managed.flag=0` 持续生效，可一键恢复托管。
- **v2.4.2 — 自定义规则（F4）**：`config/user-rules.json` 按包名/Activity 覆盖档位，优先级排序，错误规则不生效。
- **v2.4.2 — 开发者模式（F5）**：草稿 → 试运行 → 保存 → 锁定，越界拒绝、试运行自动回滚。
- **相机 / 相册临时增强（camera:boost）**：在省电、均衡档临时放开全核和频率上限，退出自动恢复。
- **按应用模式**：按包名跟随全局或指定一档，原子写 Scene XML，读回校验、失败回退。
- **四页离线 WebUI**：概览、调度、应用、功耗四页，纯本机资源，无网络依赖；v2.4.2 接入 governor 状态条、退出托管总开关、自定义规则折叠区与开发者模式页。
- **按需后台功耗记录**：1 / 2 / 5 秒采样，60 点可视图，CSV 落盘。
- **v2.4.1 只读流式读取**：`ksu.spawn` 一条只读流 → `hello` → `modes` → `snapshot` → `bye`；`StateClient` 按 seq / digest 验帧，20 秒租约，页面隐藏自动 abort，失败回退 `ksu.exec snapshot`。

## 版本关系

| 版本 | 内容 |
|---|---|
| v2.3 | 上一代策略基线 |
| v2.4 | 五档调度、相机增强、四页离线 WebUI、后台功耗记录 |
| v2.4.1 | 只改 WebUI 读取架构（只读流 + 单一快照 + StateClient）并补 4 个显示修复；不改调度策略值、相机规则、写语义 |
| v2.4.2 | native backend 解耦 Scene、温控 governor、退出托管、自定义规则、开发者模式，WebUI 全量接入；真机四档窗口验证 + 退出托管显示/还原窗口修复 |
| v2.4.1.2 | v2.4.1 调度 + safe-r3 安全回退层：事务化 Scene 备份/校验恢复、模块调度开关、智能策略/策略导入导出、应用页翻页、WebUI 修复（**当前推荐**） |

## v2.4.1.2 安全回退维护版

- 安装包：`天玑9400+_X200s_OriginOS6_v2.4.1.2_小目丁衤当二改.zip` — SHA-256 `9a7a559d6442bef9330bd5c2c5b571a8f5192a810a8978fc88392fa4bbe03025`；2,771,815 B · 67 entries
- 无作者链接备份：`天玑9400+_X200s_OriginOS6_v2.4.1.2_小目丁衤当二改_nolinks-backup.zip` — SHA-256 `3f1ec46d8278371627b79622c38ac37e94e11688729d3d4faefcc92de3e98069`
- 相对 v2.4.1：safe-r3 事务化 Scene 备份/校验恢复、模块调度开关（= Scene `dynamic_control`）、智能策略 + 策略导入导出、应用页翻页、boot 闸门与 WebUI 修复。
- 详见 [11_天玑9400+_X200s_OriginOS6_v2.4.1.2_安全回退维护发布说明.md](11_天玑9400+_X200s_OriginOS6_v2.4.1.2_安全回退维护发布说明.md)。

## 说明

- v2.4.2 已做真机实测（vivo V2458A / PD2415M，Android 16，KernelSU），实测记录与**未验证项**见 09 报告 §4、§8–§11（未验证项不要当成已通过）。
- 04 是历史评审稿，其中 ksu.io 章节已废弃；以 09 报告和 `_work/v24/module` 源码为准。
- 文本中出现的 `_work/v24/tests/...` 等文件是原开发工作区路径，未随本发布版发布；本发布版只含模块主体和说明文档。v2.4.2 的 `tools/` 因 WebUI 写操作和 selfcheck 在运行时需要，随模块一起发布。
- 本仓库暂无 LICENSE 文件；引用或再分发前请先确认其中的第三方内容各自的权利。
