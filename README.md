# 天玑 9400+ · vivo X200s · OriginOS 6 调度模块

**v2.4.1 GitHub 发布版** · KernelSU / APatch / Magisk 模块 · Android 16 / OriginOS 6

这是针对 vivo X200s（联发科天玑 9400+，OriginOS 6）的本地调度模块发布页。本仓库只保留**模块主体**和**说明文档**；构建脚本、校验脚本、测试、日志和过程文件只留在本地开发工作区。

> 个人设备适配项目，非 vivo / MediaTek 官方项目。安装需要 KernelSU、APatch 或 Magisk，会改写系统调度参数；先读完整报告再动手。

## 仓库内容

```text
.
├── README.md
├── 天玑9400+_X200s_OriginOS6_v2.4.1_小目丁衤当二改.zip   # 最终安装包
├── 05_..._v2.4.1_完整项目开发报告.md                      # ← 先读
├── 05_..._v2.4_功能设计报告.md
├── 04_..._WebUI流式数据重构方案.md
├── 02 / 03 / 06 / 01 ... .md                             # 历史方案与核验记录
└── _work/v24/module/                                     # 模块主体源码（与安装包同源）
    ├── module.prop  service.sh  common.sh  customize.sh ...
    ├── bin/      # webapi.sh, state-snapshot.sh, metrics.sh, app-config.sh ...
    ├── webroot/  # state-client.js, api.js, app.js, chart.js, index.html, app.css
    └── pack/     # 策略数据
```

**先读：** [05_天玑9400+_X200s_OriginOS6_v2.4.1_完整项目开发报告.md](05_天玑9400+_X200s_OriginOS6_v2.4.1_完整项目开发报告.md) → [05_天玑9400+_X200s_OriginOS6_v2.4_功能设计报告.md](05_天玑9400+_X200s_OriginOS6_v2.4_功能设计报告.md)。

完整报告包含：功能规格、总体架构、v2.4.1 读取链拆解、源码地图、接口、构建/测试记录、问题案例库（症状 → 根因 → 解决 → 验证）、ADR、已知残留与下一步。

## 功能速览

- **五档调度**：`powersave`、`balance`、`performance`、`fast`，兼容隐藏模式 `pedestal`；覆盖 CPU / GPU / DDR / EAS / 线程亲和 / cpuset。
- **相机 / 相册临时增强（camera:boost）**：在省电、均衡档临时放开全核和频率上限，退出自动恢复。
- **按应用模式**：按包名跟随全局或指定一档，原子写 Scene XML，读回校验、失败回退。
- **四页离线 WebUI**：概览、调度、应用、功耗四页，纯本机资源，无网络依赖。
- **按需后台功耗记录**：1 / 2 / 5 秒采样，60 点可视图，CSV 落盘。
- **v2.4.1 只读流式读取**：`ksu.spawn` 一条只读流 → `hello` → `modes` → `snapshot` → `bye`；`StateClient` 按 seq / digest 验帧，20 秒租约，页面隐藏自动 abort，失败回退 `ksu.exec snapshot`。

## 版本关系

| 版本 | 内容 |
|---|---|
| v2.3 | 上一代策略基线 |
| v2.4 | 五档调度、相机增强、四页离线 WebUI、后台功耗记录 |
| v2.4.1 | 只改 WebUI 读取架构（只读流 + 单一快照 + StateClient）并补 4 个显示修复；不改调度策略值、相机规则、写语义 |

## 说明

- 完整报告 §10 列出了**明确未完成**和长期待实机确认项（不要当成已通过）。
- 04 是历史评审稿，其中 ksu.io 章节已废弃；以完整报告 §4 的「实际实现」和 `_work/v24/module` 源码为准。
- 文本中出现的 `_work/v24/tests/...` 等文件是原开发工作区路径，未随本发布版发布；本发布版只含模块主体和说明文档。
- 本仓库暂无 LICENSE 文件；引用或再分发前请先确认其中的第三方内容各自的权利。
