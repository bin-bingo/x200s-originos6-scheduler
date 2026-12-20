# K70U-SmartGov 调度策略与技术架构分析

- 仓库：https://github.com/leaves-body/K70U-SmartGov
- 本地克隆：`H:\AI_workspace\dsh\x200s 模块\K70U-SmartGov`（main @ `9a72252`，30 commits，29 个文件 / 319,561 B）
- 版本：v2.2.2（`module.prop` versionCode=62），适配 Redmi K70 至尊版 / K70 Ultra / Xiaomi 14T Pro（`rothko`，MT6989 天玑 9300+，HyperOS，Android 14+）
- 形态：Magisk / KernelSU / APatch 通用的 root 模块（纯 POSIX shell + 一个 WebUI 页，无 native 二进制）

## 0. 一句话结论

**决策和下发分离**：`scened.sh` 是一个常驻“场景引擎”，按固定优先级调用 `decide()` 在 **balanced / powersave / performance / game_sustain** 四档间选一个 `target`，随后 `ctl.sh apply` → `tune.sh`（CPU 百分比封顶、PPM 二道锁、uclamp、cpuset、VM/网络、FPSGO/GED/MiGT 余量）+ `gpu.sh`（GPU 限频）把参数写到 sysfs/procfs/内核节点。架构是「开机钩子 → 文本配置 → 场景守护 → 执行脚本 → 状态快照/WebUI」五层，全流程靠文件（`config.cfg`、`scene`、`state`、`backup.tsv`、`mine.*`）通信，并带一套“只收紧不放宽”的归属账本和开机失败回滚。

---

## 1. 仓库结构与代码地图

| 角色 | 文件 | 规模 | 说明 |
|---|---|---|---:|
| 启动钩子 | `post-fs-data.sh` / `service.sh` / `boot-completed.sh` | 7.4K / 2.4K / 2.7K | 三个开机阶段，boot_id 幂等、boot_count 开机守卫 |
| 控制入口 | `bin/ctl.sh` | 1349 行 | 唯一命令入口：apply / status / telemetry / doctor / apps / set / setbatch / restore / disable / enable / dumplog… |
| 场景引擎 | `bin/scened.sh` | 766 行 | 常驻守护：采样 → `decide()` → apply → 写 `scene` |
| CPU 执行器 | `bin/tune.sh` | 633 行 | 三簇 CPU 封顶、PPM、uclamp、cpuset、VM、FPSGO/GED/MiGT、DDR 地板 |
| GPU 执行器 | `bin/gpu.sh` | 579 行 | 5 种 GPU 限频后端、百分比→OPP 换算、归属让位 |
| 公共库 | `bin/common.sh` | 1294 行 | 配置校验/读写、白名单、备份与恢复、mine 账本、温度采集 |
| 配置 | `config.cfg` | 163 行 | 全部可调参数默认值；装在 `/data/adb/k70u_smartgov/config.cfg` |
| WebUI | `webroot/index.html` | 14K | 通过 KernelSU WebView bridge 执行 `ctl.sh telemetry` 等 |
| 其他 | `customize.sh` / `uninstall.sh` / `action.sh` / `system.prop` / `module.prop` / `docs/` / `tests/run.sh` | | 安装迁移、卸载还原、Action 键=cycle、静态官网 |

**规模**：`bin/*.sh` 5 个脚本共 4,621 行 / 178,366 B。只有 `tests/run.sh` 36 行做文件存在性和版本一致性检查（没有单元测试）。

---

## 2. 技术架构

### 2.1 总览（调用关系）

```
Android init / 模块管理器
   ├─ post-fs-data.sh   （阻塞阶段：清锁 + 开机计数 + 连续 5 次失败→guard 回滚/停用）
   ├─ service.sh         （late_start：首刷初始档位 + 启动 scened.sh）
   ├─ boot-completed.sh  （BOOT_COMPLETED：settings、display、补 apply）
   └─ action.sh          （= ctl.sh cycle）
               │
               ▼
      scened.sh 场景引擎（常驻进程，单实例锁）
        每轮：cfg_load（热读配置）→ 采样 → decide() → target/reason
        输出：$RUNDIR/scene 快照；调用 ctl.sh apply <target> nofence
               │
               ▼
      ctl.sh apply
         ├─ tune.sh <profile>         CPU scaling_max_freq 百分比封顶 + /proc/ppm 二道锁
         │                            uclamp / cpuset / schedtune / VM / FPSGO / GED / MiGT / DDR
         ├─ gpu.sh apply <profile>    GPU 限频（devfreq / GED / gpufreqv2 / gpufreqv1 五后端）
         └─ apply_profile_link / perf_fence / apply_refresh（HyperOS 联动、SF 刷新率围栏）
               │
               ▼
      sysfs / procfs / Android settings / SurfaceFlinger → 内核/框架参数
               │
               ▼
      $RUNDIR/state、scene、telemetry(JSON) → webroot/index.html / SmartGov Manager App / 遥测
```

前端另有一条 **LSPosed FgHook** 通道：Manager 的 LSPosed 模块在 Activity 切入时把 `包名|epoch_ms` 写到 `/data/system/smartgov_fg`（`lsp_fg()` 会校验时间戳 ≥ 开机时刻且 age≤180s），scened 可毫秒级拿前台；拿不到就走 `dumpsys window`（`dmps()` 带 5s timeout）兜底，`fgsrc` 字段会标明 `lsp` / `poll` / `idle` / `off`。

### 2.2 分层解读

1. **启动/生命周期层（3 个 boot hook，分阶段幂等）**
   - `post-fs-data.sh`：读 `/proc/sys/kernel/random/boot_id` 写 `boot.post_fs_id` 防重入；清 `apply.lock` / `config.lock` / `scened.lock` / 旧 PID / 旧 boot.* 标记；`boot_count++`，**≥5 次未完成开机 → 写 `guard.disabled` + 停用模块 + 回滚 PPM/ZRAM/backup.tsv 节点 + 留 `log/guard-snapshot.log`**。此阶段不写任何调参（阻塞阶段求稳）。
   - `service.sh`（late_start）：`boot_count=0`；首次 `ctl.sh apply $_init_prof nofence` 并记 `boot.applied_id`；`SCENE_ENABLE=1` 时 `ctl.sh daemon-start`。
   - `boot-completed.sh`：`ctl.sh settings`；若 `boot.applied_id != boot_id` 补一次 apply；否则 `ctl.sh display`（补 framework 就绪后的刷新率策略）；确认 daemon 活着。
   - 全程按 `boot_id_get` 的 `boot.*_id` 标记幂等；读 `remove` / `disable` / `guard.disabled` / `user.disabled` / `disabled` 任一停用标志即退出。
2. **配置层（file-based，无服务/无数据库）**
   - `/data/adb/k70u_smartgov/config.cfg`：163 行 KEY=VALUE（`cfg_validate_kv` 有全量键名+数值范围白名单），每轮 `cfg_load` 重新 export——改配置后守护下一轮即生效；安装时 `customize.sh` 做老配置的增量迁移；升级不丢配置（数据放模块目录外）。
   - `app_profiles.cfg`：`pkg=mode[:hz]` 的分应用规则（`performance|balanced|powersave[:0|60|90|120|144]`），优先级：APPCFG 显式 > `GAME_PKGS` + `game_pkgs.txt` 游戏名单 → performance。
3. **决策层 `scened.sh`（场景引擎，主循环）**
   - 单实例：`mkdir $RUNDIR/scened.lock` + PID/cmdline 校验 + trap 清理；启动等 `sys.boot_completed`。
   - 每轮采：`screen_state`（背光节点任一>0 即亮；全 0 用 `dumpsys power mWakefulness` 二次确认）、`battery_cap`、`battery_status`、`temp_report`（单次遍历 50+ thermal_zone，返回 `t_cpu`（CPU/SoC/GPU 口径）与 `t_hard`（全量最大））、`batt_temp_c`、`fg_pkg`、`app_rule`、`app_hz_rule`、`in_night_window`。
   - 内部有 6 个**记忆闩锁变量**（`guard_hot`、`batt_sustain_hot`、`low_hit`、`chg_hot`、`hard_hot`、`gh_cool`）做回差、防抖；**屏幕点亮瞬间全部清零并 `force_reapply=1`**（避免夜间闩锁带进白天）。
   - 输出 `$RUNDIR/scene`（profile/screen/battery/charging/temp/temp_hard/temp_batt/foreground/fgsrc/fg_rule/night/game/game_hold/locked/reason/smartgov_thermal_state/temp_trend/updated）。
4. **执行层（每个档位对应一组参数写入）**
   - `tune.sh apply <P>`：按 `cpuinfo_max_freq` 从大到小自动分簇 **EFF / BIG / PRI**（小/大/超大核），`cap_pct` 取 `hwmax×PCT%` 向下吸附到 `scaling_available_frequencies` 的最近档；只降不升；写 `scaling_max_freq`；成功后 `PPM_LOCK=1` 时再写 `/proc/ppm/policy/hard_userlimit_max_cpu_freq` 当第二道锁。
   - `uclamp`：top-app `cpu.uclamp.min` / `latency_sensitive`，background/system-background `cpu.uclamp.max`；另写 `schedtune.boost`。`cpuset`：非性能档把 background → 小核 CPUs。VM/网络：swappiness、dirty_*、vfs_cache、read_ahead；MTK：FPSGO gcc_enable / boost_affinity、GED dvfs_margin_value、MiGT perf_mod；DEV_MODE 下 DDR 地板 5.5GHz；A720 硬地板 1400MHz。
   - `gpu.sh apply <P>`：`GPU_POWERSAVE_PCT=55`、`GPU_BALANCED_PCT=85`、`GAME_SUSTAIN_GPU_PCT=95`、performance 直接 `gpu_release`（满血）。`pct_to_mhz` 把百分比换算成 OPP 表索引（`(pct*(n-1)+50)/100`），再按顺序尝试 5 个后端：devfreq `max_freq` → GED `gpu_cust_upbound_freq` → gpufreqv2 `fix_target_opp_index` → `fix_target_freq` → gpufreqv1 `gpufreq_opp_freq`，成功即回读验证并记 `gpu.state`。
   - `ctl.sh` 内的框架联动：`perf_fence`（settings 三个刷新率键 + `service call SurfaceFlinger 1035 i32 <idx>` SF 显示模式锁，写 `sf.locked`）、`apply_profile_link`（HyperOS `is_smart_fps=0` / `speed_mode` / Joyose appops）、`apply_refresh`、`do_settings`（动画缩放、WLAN/BT 扫描、ZRAM swappiness、kernel trace）。
5. **状态/可观测层**
   - `ctl.sh telemetry` 输出 30+ 字段 JSON：profile、reason、power_mw、temp_cpu/temp_hard/temp_batt、foreground、fgsrc、game_hold、thermal_stage、gpu_cur/gpu_ref/gpu_lock、clusters[]、ram/swap、swappiness、fast_chg_active 等 → 供 WebUI 页面（`webroot/index.html` 用 KernelSU WebView bridge 执行 `sh /data/adb/modules/k70u_smartgov/bin/ctl.sh telemetry`）和 Manager App 展示。
   - `ctl.sh doctor`：只读自检（分簇/governor/uclamp/cpuset/温度/PPM/FPSGO/刷新率/节点权限/配置残留/冲突模块扫描）。
   - 日志：`$RUNDIR/log/module.log` 与 `scene.log`（`LOG_ENABLE=0` 默认只记 warn_always）。
6. **公共库与安全机制（common.sh）**
   - **路径白名单** `node_allowed()`：只允许 `/sys/devices/system/cpu/*`、`/sys/class/thermal/*`、`/sys/class/devfreq/*`、`/sys/kernel/*`、`/sys/module/*`、`/proc/ppm/*`、`/dev/cpuctl/*` 等固定前缀，拒 `..`、拒异常路径。
   - **写前备份** `node_backup` → `backup.tsv`（`path|value`）；settings 走 `settings.bak`；**归属账本** `mine.*`（`mine_set/mine_get`，记录“这是我写进去的值”）。
   - **只收紧、不放宽 / 让位**：每次写前比较当前值——若当前值比目标更低且不是自己的记录（`mine` 不匹配），说明原厂温控或其他模块已压频 → 放弃写、打 warn `CPU 让位 / GPU 让位 / PPM 让位`；恢复时只回滚 `mine` 一致的值，`restore_all` 有 `pending` 时不算完成。
   - **回读验证**：关键写入口写后 `read` 回读比对，不符则不记生效（`ppm_set_max`、`uclamp_w`、`gpu_lock_*` 均如此）。
   - **锁**：`config.lock`（配置事务）、`apply.lock`（串行调参，100×0.1s）、`scened.lock`（单实例）；`cleanup_stale_locks` 按 boot_id/pid cmdline 清死锁。
   - **机型守卫** `device_ok()`（ro 属性匹配 rothko / 2407FRK8EC / MT6989 / K70Ultra / 14T Pro）；不匹配时脚本自动跳过、不写节点。
   - **停用/卸载**：`uninstall.sh` / `ctl.sh disable` → `restore_all` + 写停用标记；`enable` 清标记重来；`boot_count` 开机计数 5 次守卫。

### 2.3 一次决策的数据流（分钟级）

```
LSPosed FgHook → /data/system/smartgov_fg (pkg|ms)
        ↘（无）dumpsys window 解析 mFocusedApp → 包名
scened.sh 每 tick: cfg_load → 采样 → app_rule → decide() → target/reason
        → 若 target != last: sh ctl.sh apply <target> nofence
        → tune.sh 写 CPU/PPM/uclamp… ; gpu.sh 档位；写 $RUNDIR/state
        → $RUNDIR/scene (updated 时间戳) → WebUI telemetry 刷新
```

---

## 3. 调度策略（重点）

### 3.1 档位体系：三主档 + 一个“温和稳帧”子档

| 档位 | 何时（REASON） | 干什么（默认参数） |
|---|---|---:|
| **balanced 均衡** | 日常亮屏（normal）；分应用 balanced；充电（CHARGE_PROFILE=balanced） | 三簇轻封顶（60/65/92%）、uclamp 轻加速、GPU 85% |
| **powersave 省电** | screen、night、lowbatt、heat、hot、hotall、chgheat、fastchg | 三簇封顶 50/55/92%、升频不放宽、GPU 55%、后台收小核 |
| **performance 性能** | 游戏/性能应用 `game`（前台 fg_rule=performance 或 game_hold>0） | 解除全部 CPU 封顶（100%）、uclamp 抬升到 64、GPU 满血、A720 地板 1400MHz |
| **game_sustain 游戏稳帧** | `game_thermal`（guard_hot/batt_sustain_hot 且游戏）、`chgheat_game`（充电 46°C 但 <55°C 且游戏） | 90/95/100% 温和限频、GPU 95%、uclamp 48 |

> `game_sustain` 不是 `PROFILE` 可选值，是 `decide()` 内部在“游戏/性能前台 + 已触温度阈值”时返回的中间档：不拍进 powersave（避免 120 帧骤降到 60），而是“温和限频”。`GAME_SUSTAIN_ENABLE=1` 默认开。
> 手动 `PROFILE=balanced|powersave|performance` 固定时，**也绕不过温度保护**：硬温控/充电温控先执行，`guard_hot` 时锁 performance 会被降成 game_sustain（`heat_locked` 也可降 powersave），`batt_sustain_hot` 同理。

### 3.2 默认参数表（`config.cfg` v2.2.2，`tune.sh` 的 PCT 映射）

| 档位 | 超大核 prime（`*_PCT_BIG`）| 大核 big（`*_PCT_MID`）| 小核 eff（`*_PCT_LITTLE`）| GPU |
|---|---:|---:|---:|---:|
| balanced | 60% | 65% | 92% | 85% |
| powersave | 50% | 55% | 92% | 55% |
| game_sustain | 90% | 95% | 100% | 95% |
| performance | 100%（不封顶）| 100% | 100% | 满血（`GPU_GAME_MAX_MHZ=0`→释放） |

- 百分比是相对该簇 `cpuinfo_max_freq` 的封顶，`cap_pct` 会**向下吸附**到 `scaling_available_frequencies` 最近的可用频点，**只降不升**；小核（eff）非性能档另有 `CPU_FLOOR_MHZ=1400` 硬地板，不压破。
- `PPM_LOCK=1`：cap_pct 成功后再叠 `/proc/ppm/policy/hard_userlimit_max_cpu_freq` 的 MTK PPM 硬锁（cluster 0/1/2 的 target 频率来自 mine 记录），原厂调度顶不穿。
- uclamp 默认（`tune.sh:415-418`）：top-app `uclamp.min` = balanced 28 / powersave 0 / game_sustain 48 / performance 64；background `uclamp.max` = 50/35/60/max；system-background `uclamp.max` = 75/55/80/max；top-app `latency_sensitive` = 1/0/1/1；`schedtune.boost` = 0/0/5/15。
- CPU governor 的 `up_rate_limit_us`：只有 powersave 可设 `POWERSAVE_UP_RATE_US`（默认 0=不限速还原原值），其余档 `rw` 还原。`down_rate_limit_us` 各档还原。
- 内存：swappiness balanced 100 / powersave 80 / game_sustain 100 / performance 100；read_ahead_kb 分别 128/64/128/256；dirty_writeback 1500/3000/1500/500 等。
- MTK_GAME_TUNE=1：performance/game_sustain → FPSGO `gcc_enable=1`、`boost_affinity=1`、GED `dvfs_margin_value=599`、MiGT `perf_mod=2`；其余档 0/0/520/1。
- 其他：`DEV_MODE=0`（所有开发者子开关默认关）、`FAST_CHG_ENABLE=0`、`BYPASS_CHARGE=0`、`CHARGE_LIMIT_PCT=0`、`DDR_FLOOR_BOOST=0`、`KERNEL_TRACE_OFF=0`、`SCAN_TWEAK=1`、`SMART_FPS_OFF=1`、`REFRESH_ENABLE=0`、`GAME_SF_LOCK=0`、`PERF_LOCK_HZ=0`。

### 3.3 `decide()` 的完整优先级链（`scened.sh:341-499`，命中即 `return 0`）

| 顺序 | 条件（默认阈值）| TARGET / REASON |
|---|---|---:|
| 1a | `t_hard ≥ HARD_THERMAL_ALL_C` 100（全传感器 max，**无回差**，防烧兜底）| powersave / hotall |
| 1b | `t_cpu ≥ HARD_THERMAL_C` 85 → 3°C 回差（≤82 才清）；`game_hold>0` 时改 `HARD_THERMAL_GAME_C` 90，且退游戏后 `gh_cool=4` tick≈60s 宽限 | powersave / hot |
| 2 | 充电中 `t_batt ≥ CHG_THERMAL_C` 46（2°C 回差）：若在游戏且 `t_batt < CHG_THERMAL_GAME_C(50)+5` | game_sustain / chgheat_game；否则 powersave / chgheat |
| 3 | `guard_hot`：`t_cpu ≥ THERMAL_GUARD_C` 78（≤74 才清，4°C 回差）| 游戏 → game_sustain / game_thermal；非游戏 → powersave / heat |
| 4 | `batt_sustain_hot`：`t_batt ≥ GAME_BATT_SUSTAIN_C` 41（≤39 清，2°C 回差）→ 游戏 → game_sustain / game_thermal |
| 5 | 手动锁定 `PROFILE=balanced/powersave/performance`：guard_hot 时 performance→game_sustain（否则 powersave / heat_locked）；batt_sustain_hot 且锁 performance→game_sustain；否则 `locked_target` / locked |
| 6 | 游戏/性能应用前台：`屏幕亮 && (fg_rule=performance || game_hold>0)` → guard_hot/batt_sustain_hot 则 game_sustain，否则 performance / game |
| 7 | 非游戏 `guard_hot` → powersave / heat |
| 8 | 亮屏且 `app_profiles.cfg` 显式 `powersave|balanced` → 该档 / app |
| 9 | 充电：`DEV_MODE && FAST_CHG_ENABLE && fast_chg_active` → powersave / fastchg；否则 `CHARGE_PROFILE`（默认 balanced）/ charge |
| 10 | `cap ≤ LOW_BATTERY` 20（≥23 才清，3% 回差）→ powersave / lowbatt |
| 11 | 息屏且 `SCREEN_OFF_POWERSAVE=1` → powersave / screen；`NIGHT_ENABLE=1` 且 23:30–07:00 → powersave / night |
| 12 | 兜底 → balanced / normal |

### 3.4 时间维度的策略参数

| 项 | 默认 | 行为 |
|---|---:|---|
| `POLL_SCREEN_ON` | 15s | 亮屏主循环间隔（<5 强制 15）；按 5s 分片睡，每片查 `module_disabled` |
| `POLL_SCREEN_OFF` | 120s | 息屏主循环间隔（<30 强制 120）；按 20s 分片，每片 `screen_state_fast`（纯 sysfs 背光）探到亮屏立即跳出 |
| `REAPPLY_TICKS` | 20 | 亮屏且无档变时每 20 tick（≈5 分钟）重刷一次 `ctl.sh apply ... nofence`，对抗系统/原厂覆盖 |
| 亮屏瞬间 | `force_reapply=1` | 重置 5 个温度/电量闩锁 + 强制重刷一次 |
| `GAME_STICKY_S` | 60s | 前台 `fg_rule=performance` 每 tick 把 `game_hold=GSTICK`；离场后按 slept 扣，屏幕亮且非性能前台按 **3 倍速** 衰减（60s 粘滞 ≈20s 退），回小窗/回消息再回游戏仍宽容 |
| 游戏高负载分片 | 6s | `game_hold>0` 且目标 performance/game_sustain 时，每 ≤6s 醒来重下 `fence`（刷新率围栏），防 PowerKeeper 暗切 60Hz |
| `SCREEN_OFF_MAINT` | 0（关）| 息屏未充电每 2h `dumpsys deviceidle step` 一次 |
| 夜间窗口 | 23:30–07:00 | `in_night_window()` 支持跨午夜比较 |

**回差（hysteresis）设计**：hard 85→82（3°C），guard 78→74（4°C），batt_sustain 41→39（2°C），chg 46→44（2°C），low 20→23（3%），fast-chg 42→40（2°C），charge limit 80–95（2%）。**所有这些闩锁只在屏幕点亮时清零**（`scened.sh:553-559`），平时保持，避免在阈值边上反复切档。

### 3.5 “只收紧不放宽”与归属账本（贯穿调度核心）

- 每次写节点前 `node_backup` 记原值到 `backup.tsv`；写成功 `mine_set "cpu.<policy>"` 记“我方写入值”。
- `cap_pct` / `gpu_apply_max` / `ppm_set_max`：若当前值低于目标且**不是我方记录**（原厂温控已限）→ `让位` 直接 return（warn_always 打印“CPU 让位/GPU 让位”），绝不顶穿原厂限制；
- `release_cap`（解锁）只在 `mine == 当前值` 时把 `scaling_max_freq` 写回 `cpuinfo_max_freq`（硬最大），否则保留；`gpu_release` 逐节点只重置“仍等于我方记录”的节点，其他节点一律保留。
- `restore_all` 按 `backup.tsv` 逐条原值回写（充电节点特判 input_suspend→0、charging_enabled→1、scaling_max_freq→硬件最大），还有 pending 时不删除备份，可重试。
- 系统设置类的写入也走 `settings.bak` 原值 backup；还原时只恢复本模块记录过的键。

### 3.6 预设的其它联动（默认关闭，DEV_MODE 开）

- 恒温充电加速 `FAST_CHG_ENABLE`：充电、非游戏、`t_batt < FAST_CHG_MAX_C 42` → 写 `/sys/class/thermal/thermal_message/sconfig=6`；到阈值还原。`fast_chg_active` 是独立 latch。
- 游戏旁路供电 `BYPASS_CHARGE`、充电上限 80/85/90/95 `CHARGE_LIMIT_PCT`（2% 回差、写充电节点）、性能档 `speed_mode`、`SMART_FPS_OFF`（写 `system/is_smart_fps=0` 防动态刷新率暗降）、DDR 地板、`KERNEL_TRACE_OFF` 等只在 DEV_MODE=1 时生效。
- 刷新率围栏：只有 `app_hz_rule`（APPCFG 里的 `:hz`）或 `GAME_SF_LOCK=1` 且有 `PERF_LOCK_HZ` 时，`ctl.sh fence full|refresh <hz>`：`full` 调 settings 三键+SurfaceFlinger 1035 的 config index；`refresh` 只调 settings。默认 `GAME_SF_LOCK=0`、`PERF_LOCK_HZ=0` → 默认关闭。

---

## 4. 架构与策略评述

**做得好的点**

1. **决策/执行解耦**：`decide()` 是纯函数式 if 链，只产 `target` + `reason`；执行器可独立 `ctl.sh apply`，也方便手工验证。`reason` 字段完整回传 `scene`/telemetry，可解释性强。
2. **多级温控是“梯度”而不是单阈值**：全量 100→hard 85→guard 78→batt_sustain 41→low 20，其外还有充电 46 独立口径；再加 2–4°C 回差 + 亮屏闩锁重置 + 游戏 60s 宽限/粘滞，专门解决温度抖动边界（代码注释多处引 v1.x 实测 bug）。`temp_report()` 还专门把 CPU/SoC 口径与全量口径分开（PA/充电 IC 常年80°C+ 的误触发），不是简单 max all。
3. **防御性极强**：白名单、备份、mine 账本、回读、让位、多锁、bootloop guard、机型 guard、失败 pending 保留。这套“只收紧不放宽”的机制覆盖了和原厂 Thermal HAL / 其它调度模块共存的场景（README 明确“不保证其他机型兼容”，“勿与 Scene 等叠用”）。
4. **零依赖、可逆**：纯 POSIX shell，无 native/模块代码；几乎所有写都先备份；`ctl.sh restore` 一键。文件式状态方便 WebUI 和 `dumplog` 诊断。
5. **省电的小细节**：单次 thermal_zone 遍历 <5ms 的“零 fork 温度采集”、息屏分片 20s 纯 sysfs 背光、`screen_state_fast` 避免 dumpsys 唤醒、`cfg_load` 每轮热读、`reapply` 与 `force_reapply` 防原位覆盖。

**阅读时发现的注意点（文档 vs 代码）**

- README 的优先级链写成「锁定档 > 绝对温度兜底 > 游戏/性能应用 > …」是示意；**代码实际是硬温控/充电温控最先判，`locked` 在它们之后**（注释：“手动锁档也不能绕过温度保护”，`scened.sh:427-442`）。以 `decide()` 为准。
- README `它做什么` 的 performance 行仍写“含 120s 粘滞”，但 v2.0.18 已把 `GAME_STICKY_S` 默认从 240→60（`config.cfg:34`，`customize.sh` 有迁移注释），**默认实际是 60s**。`scened.sh:518` 的 `GSTICK=120` 初值是死变量，循环第一行 `GSTICK=$(cfg_get GAME_STICKY_S 60)` 覆盖。
- `config.cfg` 的 `*_PCT_BIG` 指“超大核 prime”、`*_PCT_MID` 指“大核 big”、`*_PCT_LITTLE` 指“小核 eff”，和 `tune.sh` 的 role 映射一致（别被字面 BIG 误导）。
- README “三档”只算用户可选的 balanced/powersave/performance；代码内还多一个不可手选的 `game_sustain`（热门过热温和档）。
- `tests/run.sh` 只查文件存在/版本号/CRLF，无行为单测——策略正确性靠 `ctl.sh doctor` 和真机日志 `scene.log` 验证。

---

## 5. 快速阅读入口（行号）

- 决策：`bin/scened.sh:341-499` `decide()`；主循环 `bin/scened.sh:539-766`；game_hold 设定 `:598-601`，衰减 `:757-763`。
- CPU 调参：`bin/tune.sh:221-311` `apply_pol()`；uclamp `:415-418`；`bin/tune.sh:313-315` 簇调用。
- GPU：`bin/gpu.sh:466-500` `gpu_apply_profile()`；`:409-450` `gpu_apply_max`；`:437-447` 五后端顺序。
- ctl：`bin/ctl.sh:939-1347` 命令分发；`:958-977` apply；`:279-368` perf_fence。
- 公共：`bin/common.sh:506-546` node_allowed；`:552-580` node_backup；`:132-240` cfg_load/校验；`:713-850` restore_all。
- 配置：`config.cfg:38-125` 温度/CPU/GPU 默认；`:107-115` 轮询。
