# 天玑9400+ · vivo X200s · OriginOS 6 · 调度 v2.3 小目丁衤当二改适配说明

- 参考原件：`F:\Downloads\` 下的天玑9500 版 v2.3 原始 zip（原始参考包，保持未改动）
- 主包（按更新日志的 DDR=754MHz 口径）：`天玑9400+_X200s_OriginOS6_v2.3_小目丁衤当二改_署名定稿.zip`
  - 2682003 字节，77 条目，SHA-256：`6c768a09233809aa35133c4ac28fad2a54a2446cd812eba5f946fdc42d7b4b8d`
- 对照包（DDR 严格取原包内 1542→1532MHz 口径）：`天玑9400+_X200s_OriginOS6_v2.3_小目丁衤当二改_DDR原包值版_署名定稿.zip`
  - 2682070 字节，77 条目，SHA-256：`0494f4e4425a97f0ed173eeeb3847bd96fd4d0d7891055ddbee100de4bd065f8`

署名：**（二改） 小目丁衤当，原作：梨花雨**。署名 **小目丁衤当**（酷安：https://www.coolapk.com/u/4225416），其后注明原作者 **梨花雨**（酷安：https://www.coolapk.com/u/25413250）。本次二改引用原作者 v2.3 的调度框架与配置做二次适配，非原作者发布。WebUI 的版本行、hero 与页脚显示同一署名，并将两人姓名分别链接到各自酷安主页；README、安装/操作提示、module.prop、Scene manifest 与 `/data/powercfg.json` 同步；安装器不自动打开浏览器。

两个包只有 8 个文件不同（`common.sh`、`payload.sha256`、`policy.json`、`README.txt`、`bin/boot-policies.json`、`bin/profile-values.sh`、`pack/ddr_mapping.conf`、`pack/profile.json`），差异仅在与 DDR 最小档相关的数值及说明。CPU、GPU、线程规则、文案其余部分一致。

## 0. 先看：v2.3 原包与更新日志有两处对不上

1. **DDR：更新日志说省电/均衡最低频回到 754MHz；包内实际把 1542 放在更多位置。**
   - 原包 `pack/profile.json` 的 `$ddr_freq_min`：`common_active=2068`，其余 7 个（`common_inactive`、`powersave_active`、`powersave_inactive`、`balance_active`、`shortvideo_powersave`、`shortvideo_balance` 及 reset 中的统一回退）= `1542`。
   - 原包 `policy.json` 的 active/inactive DDR、`bin/profile-values.sh` 的 `HP_ACTIVE_DDR`/`HP_INACTIVE_DDR`、`bin/boot-policies.json` 中 8 个模式的 DDR 均为 1542；只有 app 性能档为 2068。
   - 原包 `README.txt` 仍写旧版 1600/1200/1550、GPU 46 等，是旧文档；本次适配版 README 已按实际新表重写。
   - 这很可能是原作者打包/生成配置时漏改，不是我们读错。原 zip 的 `payload.sha256` 45 条全部校验通过，文件未损坏。
   - **处理**：主包按你贴的更新日志，把原包 1542 对应项统一改成 9400+ 实机确实支持的 `754000000`（最低档按需升频）；原包 2068 只对齐到最近的 `2067000000`。对照包则保留原包字面 1542 → 最近真实档 `1532000000`。两份都可用，按你的取向选。
2. **线程规则 JSON 没随 TSV 更新。**
   - 原包 `bin/thread-rules.tsv` 已加入“短视频（21组）”和“音乐（22组）”，但 `bin/thread-rules.json` 仍是 v2.1 的 20 条；`bin/hp-affinity` 的 Go 源码只读 JSON，不读 TSV。若不修，新增的短视频/音乐约束实际不生效（且 `com.netease.cloudmusic` 仍留在旧“优先大核”规则14里）。
   - **两版均已修**：从规则14移除 `com.netease.cloudmusic`；追加短视频7包（main 4-6、render 4-6、other 0-5）和音乐4包（main 0-5、render 0-5、other 0-3）两条。修改后 `bin/thread-rules.json` 为 22 条，JSON 解析与 Go `Rule`/`AppRules` 字段匹配。

## 1. 硬件基准（此前从本台 X200s 实机读取）

- 设备：vivo X200s，型号 `V2458A`，平台 `mt6991`（天玑9400+），OriginOS 6 / Android 16 / SDK 36，KernelSU。
- CPU 拓扑与真实 OPP（`scaling_available_frequencies`）：

| 簇 | CPU | 核心 | 最高 | 最低 | 档数 |
|---|---|---|---:|---:|---:|
| policy0 | CPU0-3 | 4×Cortex-A720 | 2400000 | 339000 | 22 |
| policy4 | CPU4-6 | 3×Cortex-X4 | 3300000 | 622000 | 28 |
| policy7 | CPU7 | 1×Cortex-X925 | 3730000 | 798000 | 30 |

- GPU：`/proc/gpufreqv2/stack_working_opp_table` / GED 的 52 档表，索引 0..51，最高 1612000、最低 338000kHz，步进 26MHz，末尾 338 有重复（0=最高频，数字越大频率越低）。注意 `/sys/class/devfreq/48000000.mali/available_frequencies` 只有 46 个（少了顶部 1612/1586/1560/1534 四档），**不能拿这 46 项编号当 GED 索引**。
- DDR：`/sys/class/devfreq/mtk-dvfsrc-devfreq/available_frequencies`（Hz）：
  `754000000, 1532000000, 2067000000, 3094000000, 4212000000, 5460000000, 6370000000, 7488000000, 8528000000, 9594000000`（10 档）。

## 2. CPU 定标办法

拓扑与原天玑9500相同（簇数、CPU编号一致），只换频点表。沿用 v2.1 适配的同一规则：每个离散档先按“9400+簇峰值 ÷ 9500簇峰值”折算（旧峰值取 2700/3500/4210MHz），再吸附到该簇 9400+ 真实 OPP 中最近的一档；平手取小，低于新表最低档的抬到该簇最低档。**这是启发式比例映射，不是 vivo 官方调优值。**

| 档位 | 9400+ 最高（pro/mini 顺序：小/中/大） | GPU 索引 |
|---|---|---:|
| powersave_active | 1400 / 1300 / 1400 MHz | 36 |
| powersave_inactive | 1100 / 1100 / 1000 | 42 |
| balance_active | 1800 / 2100 / 2100 | 24 |
| balance_inactive | 1800 / 1900 / 1800 | 沿用（不单独改） |
| performance.app 上限 | 2100 / 2500 / 2700 | 8（active preset） |
| fast.app 上限 | 2200 / 2800 / 3100 | 6 |
| pedestal.app 上限 | 2400 / 3000 / 3200 | 6 |
| shortvideo_powersave | 1300 / 1300 / 1300 | 38 |
| shortvideo_balance | 1500 / 1600 / 1600 | 30 |
| common_app / common_gaming | — | 20 / 5 |

- 省电 active 的 min  = 339 / 622 / 798 MHz；EAS 裕度 6/4/4、CPU6 下线/CPU7 保留、cpuset 与 top-app 借用等结构保持 v2.3。
- 已校验：`pack/profile.json` 51 个 `@cpu_freqs_min/max` 项、`pack/_games.json` 30 个，加 `bin/boot-policies.json` 11 个模式×6 个 Min/Max 共 66 项，全部属于对应簇真实表；各 preset 的 min≤max。

## 3. GPU OPP 索引映射

原 9500 按 57 档 `1716 - 26*i MHz`；新 9400+ 按 52 档表查同频档：

| 原 9500 索引 | 频率 | 新 9400+ 索引 |
|---:|---:|---:|
| 40 | 676 MHz | 36 |
| 42 | 624 MHz | 38 |
| 34 | 832 MHz | 30 |
| 46 | 520 MHz | 42 |
| 28 | 988 MHz | 24 |
| 24 | 1092 MHz | 20 |
| 12 | 1404 MHz | 8 |
| 10 | 1456 MHz | 6 |
| 9 | 1482 MHz | 5 |

已应用到 `pack/profile.json` 的 `$gpu_max_freq`（11处）、`bin/boot-policies.json` 的所有 Modes、`common.sh` 的 `hp_apply_standalone` 四组 `gpu=`、`bin/profile-values.sh` 的 `HP_GPU_MAX_INDEX`。实际用到的索引均 ≤42（合法 0..51）。

## 4. DDR

- **主包**：原包中所有 `1542` 的语义位置（profile 7处、boot-policies 8个模式、policy、profile-values、common 的 powersave/balance standalone、ddr_mapping 最低档）统一为 `754000000`；原 `2068` 对齐为 `2067000000`。`common_active` 仍是 2067；性能/极速/底座 standalone 的 DDR 仍是 2067。
- **DDR 原包值版**：上述 1542 全部映射到最近的 `1532000000`；2068→2067000000。只影响最低档等值，不改变任何 CPU/GPU。
- `pack/profile.json` 中 `$ddr_freq_min` 8 处（含 reset/回退）均落在 `{754000000,2067000000}`(主包) 或 `{1532000000,2067000000}`(对照)。
- `pack/ddr_mapping.conf` 已把右侧 DDR 档位按 9400+ 实际表重标（如 2068→2067、5480→5460、6378→6370、8533→8528，最低 1542→主包754/对照1532），左侧 CPU 阈值按大簇峰值比 3730/4210 吸附到新表（属于启发式）；该文件包内没有 shell 脚本引用，实际是否被 Scene 读取仍需真机验证。打印结果（主包）：
  - `APP  2700:7488 2200:6370 1900:5460 1600:4212 1200:3094 798:2067 0:754`
  - `GAME  3100:9594 2700:8528 2300:7488 1900:6370 1600:5460 1200:4212 0:3094`
  - `PERF  3000:9594 2700:8528 2300:7488 1900:6370 1600:5460 1200:4212 0:3094`
- 说明：`common.sh` 的 `hp_snap_ddr` 是“取 available 中 >=target 的最小档”。由于 9400+ 没有 1542、有 1532(低于1542)，所以必须先把目标静态改成实际存在的档位；否则会从 1542 直接跳到 2067。本次已避免。

## 5. 其他改动

- 平台/系统文案：`天玑9500→天玑9400+ X200s`、`OriginOS 7→OriginOS 6`、`Android 17→Android 16`、`C1-Ultra→Cortex-X925`、`C1-Premium→Cortex-X4`（`module.prop`、`README.txt`、`action.sh`、`customize.sh`、`webroot/index.html`、`pack/manifest.json`、`common.sh` 内的 `/data/powercfg.json` name）。
- 版本保持原包 v2.3 / versionCode 450；Scene manifest versionCode 2026121804，version `v2.3 (天玑9400+ X200s · 小目丁衤当二改)`，author=`小目丁衤当`，authorUrl=`https://www.coolapk.com/u/4225416`，originalAuthor=`梨花雨`，originalAuthorUrl=`https://www.coolapk.com/u/25413250`，credit=`（二改） 小目丁衤当，原作：梨花雨`，name=`小目丁衤当二改`；模块 id 仍 `hp_scene_n1_ps`（覆盖升级同 id）。
- 署名采用「（二改） 小目丁衤当，原作：梨花雨」：WebUI hero/页脚中 **小目丁衤当**、**梨花雨** 两个姓名分别可点击到各自酷安主页；README、module.prop description、action.sh、customize.sh 展示同一署名并附各自酷安链接；manifest 与 `/data/powercfg.json` 新增 `credit` 字段，保留 author/originalAuthor 及 URL。安装器仍不自动打开浏览器；调度逻辑与数值未因署名调整而改变。
- `README.txt` 按 v2.3 实际改后数值重写，不再沿用原包 README 里过时的 1600/1200/1550、GPU46 等旧说明。
- 相对 `_src_9500_v23` 改动的文件（15 个）：`README.txt`、`action.sh`、`bin/boot-policies.json`、`bin/profile-values.sh`、`bin/thread-rules.json`、`common.sh`、`customize.sh`、`module.prop`、`pack/_games.json`、`pack/ddr_mapping.conf`、`pack/manifest.json`、`pack/profile.json`、`payload.sha256`、`policy.json`、`webroot/index.html`。其余 56 个文件逐字节一致（含 4.6MB 的 `bin/hp-affinity`、reference、图标/webroot 其余内容）。

## 6. 完整性检查（两版均做）

- `payload.sha256` 45 条全部按新内容重算并重新读取校验：0 条不匹配。
- JSON 全部可解析；所有频点/索引校验 0 错误；thread-rules JSON 22 条字段正确。
- WSL `bash -n` 检查 16 个 shell 文件：全部通过。
- 所有文本文件保持 LF 行尾；二进制未改动。
- zip 77 条目，`testzip()` 无损坏；解包内容与 build 目录逐字节一致。
- 相对源包的文件数 71→71，无缺失、无多余。

## 7. 尚未做的事

- **已实机刷入 vivo X200s（V2458A，Android 16 / OriginOS 6）并验证 v2.3**（2026-12-19，见第 8 节）。
- 下次连上后可验证：`su -c 'sh /data/adb/hp_scene_n1_live/status.sh'`、`cat /sys/kernel/ged/hal/custom_upbound_gpu_freq`、`cat /sys/kernel/ged/hal/custom_boost_gpu_freq`、`cat /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq`、`cat /sys/devices/system/cpu/cpufreq/policy0|4|7/scaling_max_freq`；以及 Scene 是否能按新 `thread-rules.json` 对抖音/音乐App应用 cpuset。尤其 DDR=754 虽然旧机实测可设，但主包全部模式用754是否省电/流畅需真实体验确认。
- 提醒：本机之前确认 KernelSU 安装后**不能用 `adb reboot` 硬重启**（会掉临时 root），请在 KernelSU 管理器里软重启；原有 `vivo_x200pro_cpu_saver` 若仍启用会与本模块争抢 CPU 调频，保持禁用。

## 备注：原包 README & 数值映射的已知限制

- 全量 CPU 相对比例映射平均误差约 <2 个百分点，但与 v2.3 原版在个别档可能抹平梯度（如 shortvideo tops 同为 1.3G），属近似而非官方。
- GPU 索引以 `stack_working_opp_table` 52 档为准；若 vivo 实际 GED 工作表略有差异，需要真机 `custom_upbound_gpu_freq` 回读核对。
- 参考的 v2.3 包内版本号是 `version=2.3`, `versionCode=450`；我没有擅自改成 2.2/其他。

## 8. 软重启后自动启动修复（2026-12-19 实机验证）

- 现象：v2.3 安装后，用 KernelSU 的「软重启」（`ksud soft-reboot`）时 `service.sh` 虽被 KernelSU 的 on_services 阶段调用，但 supervisor 没有起来；需手动 `su -c 'sh /data/adb/modules/hp_scene_n1_ps/bin/launch.sh /data/adb/modules/hp_scene_n1_ps'` 才有 supervisor（手动启动后状态正常：phase=guarding、policy 1800/2100/2100）。原 `service.sh` 只有 3 行、立即 exec launch.sh；到达时 `sys.boot_completed` 仍为 0、cgroup 未就绪，controller 的 `isolate_controller` 无法完成而 exit 20。
- 修复：`service.sh` 改为先等 `sys.boot_completed=1`（最多 180 秒，每秒一次），再 sleep 2 秒后 `exec /system/bin/sh "$MODDIR/bin/launch.sh" "$MODDIR"`。只改 `service.sh` 一个文件（86→331 字节），并同步更新 `payload.sha256` 的 service.sh 行（新 sha256=1968d39fd2374ecada55489f3ae08ec142533c505fff542a22386f4d2eb92819）。
- 实机验证（vivo X200s，adb <device-serial>，`ksud soft-reboot`）：16:14:40 发起 → 24 秒后 sys.boot_completed=1 → 16:15:28 `SUPERVISOR pid=12655 isolated from app cgroups` → 16:15:40 `ENGINE_READY`，policy0 max=1800000 / policy4 max=2100000 / policy7 max=2100000，随即 phase=guarding；**没有手动执行 launch.sh，自动启动成功**。
- 两版 v2.3 定稿 zip 都已包含此修复并重打（zip 大小/哈希见顶部）；v2.1 包不受影响。
