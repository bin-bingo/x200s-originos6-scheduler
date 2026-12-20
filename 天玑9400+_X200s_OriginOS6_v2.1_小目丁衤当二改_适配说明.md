# 天玑9400+ · vivo X200s · OriginOS 6 适配说明（v2.1 小目丁衤当二改 · 历史版本）

参考原件：`F:\Downloads\` 下的天玑9500 版 v2.1 原始 zip（原始参考包，保持未改动）

署名：**（二改） 小目丁衤当，原作：梨花雨**。署名 **小目丁衤当**（酷安：https://www.coolapk.com/u/4225416），其后注明原作者 **梨花雨**（酷安：https://www.coolapk.com/u/25413250）。本版引用原作者 v2.1 的调度框架与配置做二次适配，非原作者发布。本版已被 v2.3 小目丁衤当二改取代，仅作历史归档。
适配成品：`天玑9400+_X200s_OriginOS6_v2.1_小目丁衤当二改_署名定稿.zip`（2,681,308 字节，SHA-256：`6df62579f139ac109a3c6bf9db534ca14735105981af428090a72136598b6b62`）

## 改了什么

### 1. CPU 频点改到天玑9400+实机 OPP 表

- 拓扑：4×Cortex-A720 2.40GHz（policy0，CPU0-3）→ 3×Cortex-X4 3.30GHz（policy1，CPU4-6）→ 1×Cortex-X925 3.73GHz（policy2，CPU7）。簇数和 CPU 编号顺序与原天玑9500一致，只替换频点。
- 原 preset 的每个 CPU 上限/下限，先按“新簇峰值 ÷ 原簇峰值”等比例折算，再吸附到该簇真实 OPP 表里最近的一档；低于新簇最低频的旧值抬到新簇最低档（339000 / 622000 / 798000 kHz）。
- 涉及：`pack/profile.json` 的 presets/schemes、`bin/boot-policies.json` 的 Modes（Min/Max/GPU）、`bin/profile-values.sh`、`common.sh` 的 `hp_apply_standalone` 四组 case、`pack/_games.json` 的 modes（含 `fas.freq` / `fas.big_min_freq` / `fas.middle_min_freq`）。
- 共校验 157 个 CPU 频点值，全部属于对应簇的 9400+ OPP 表。

### 2. GPU OPP 必须按频率重新映射索引（不能照抄旧 index）

原天玑9500 是 57 档 GPU OPP（最高 1716 MHz），天玑9400+ 是 52 档（0..51，最高 1612 MHz，最低 338 MHz），同 index 频率不同，所以按“相同频率”换算：

| 旧 9500 index | 旧频率 | 新 9400+ index |
|---|---:|---:|
| 46 | 520 MHz | 42 |
| 28 | 988 MHz | 24 |
| 24 | 1092 MHz | 20 |
| 12 | 1404 MHz | 8 |
| 10 | 1456 MHz | 6 |
| 9 | 1482 MHz | 5 |
| 32 | 884 MHz | 28 |
| 30 | 936 MHz | 26 |

`pack/profile.json` 的 `$gpu_max_freq`、`bin/boot-policies.json` 的 GPU、`common.sh` 的 `gpu=`、`bin/profile-values.sh` 的 `HP_GPU_MAX_INDEX` 均已改。实机可用
`cat /proc/gpufreqv2/stack_working_opp_table` 核对当前机器的 GPU OPP 表。

### 3. 文案与系统标识

`module.prop`、`README.txt`、`action.sh`、`customize.sh`、`webroot/index.html`、`pack/manifest.json` 中的 天玑9500 → 天玑9400+ X200s；OriginOS 7 → OriginOS 6；Android 17 → Android 16；C1-Ultra/C1-Premium → Cortex-X925/Cortex-X4。README 的省电模式 active 从原 1600/1200/1550 改为 1400/1100/1400，inactive 1200/1200/1100 改为 1100/1100/1000（对应 `policy.json` 的新频点）。

### 4. 完整性校验

- `payload.sha256` 的 45 条 sha256 已按新文件内容重算，逐条校验通过。
- 未动：DDR 频点（1542/2067/754 MHz，DDR 不是本次瓶颈）、`pack/ddr_mapping.conf`（无脚本引用的旧遗留表，原样保留）、其余未列出的文件逐字节一致。

## 改动文件（13 个）

`action.sh`、`common.sh`、`customize.sh`、`module.prop`、`payload.sha256`、`policy.json`、`README.txt`、`bin/boot-policies.json`、`bin/profile-values.sh`、`pack/manifest.json`、`pack/profile.json`、`pack/_games.json`、`webroot/index.html`

## 真机复核（已连上 X200s）

- 无线 adb 设备 `<device-serial>`，型号 `V2458A`（`PD2415`），Android 16 / SDK 36，`ro.vivo.os.version=16.0`，内核 `6.6.127-android15-8-g3b723d0e8507-abogki558077879-4k`。
- `/sys/devices/system/cpu/cpufreq/policy0|4|7/scaling_available_frequencies`：22 / 28 / 30 个，最高 2400000 / 3300000 / 3730000，最低 339000 / 622000 / 798000 —— 与配置表一致。
- `/proc/gpufreqv2/stack_working_opp_table`：52 行（索引 49–51 均为 338000），`[0]=1612000`、`[24]=988000`、`[42]=520000` —— 所有 GPU 索引都按此表核对；`/sys/kernel/ged/hal/total_gpu_freq_level_count=52`，`opp_logs` 去重后 50 个频点。
- 包内 157 个 CPU 频点值全部属于对应簇的实机 OPP 表。

## 安装

按原件方式：Root 管理器（KernelSU / APatch / Magisk）刷入 zip，安装后无需重启。安装后查看：
`su -c 'sh /data/adb/hp_scene_n1_live/status.sh'`
