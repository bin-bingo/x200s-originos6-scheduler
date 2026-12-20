天玑9400+ X200s OriginOS 6 调度 v2.4.1（小目丁衤当二改）

（二改） 小目丁衤当，原作：梨花雨
二改作者酷安：https://www.coolapk.com/u/4225416；原作酷安：https://www.coolapk.com/u/25413250

【适配边界】
- 仅面向联发科天玑9400+ · vivo X200s（1×Cortex-X925 + 3×Cortex-X4 + 4×Cortex-A720）。
- 目标系统：vivo X200s · OriginOS 6（Android 16）；模块 id、Scene 数据目录与备份逻辑沿用 v2.3。
- Root：KernelSU / APatch / Magisk。首次激活、升级或降级后按你的设备流程软重启；不要以硬重启替代 KernelSU「软重启」，临时 Root 掉线后需重新取得。
- 不修改原厂热保护阈值；不接管刷新率。未完成真机长测前，不把“更省电/更流畅”当作已验证结论。

【v2.4 功能】
1. 五档调度底座：powersave / balance / performance / fast，及兼容 Scene 的隐藏 pedestal。
   - 省电 active：CPU 上限 1400/1300/1400 MHz，DDR754，GPU 索引36；CPU6 关、CPU7 开，top-app 可借用 CPU7。
   - 省电 inactive：CPU 上限 1100/1100/1000 MHz，DDR754，GPU 索引42。
   - 均衡 active：CPU 上限 1800/2100/2100 MHz，DDR754，GPU 索引24，八核在线。
   - 性能/极速/隐藏底座以及短视频、游戏、音乐、inactive 规则，继续使用与 v2.3 对齐的实机 OPP/线程策略。
   - 修正 boot seed 与最终 profile 的 GPU/cpuset 不一致；DDR 自动吸附到 9400+ 实机 10 档。
2. 相机 / vivo 相册临时增强（camera:boost）：
   - 仅在 powersave/balance 推出；进入后全核在线，CPU 上限 2100/2500/2700，GPU6，DDR2067，top-app=0-7。
   - 相机与相册互相切换（经系统权限弹窗/分享面板）保持租约；离开到普通应用先经 650ms 去抖再回基础模式，回桌面立即释放。
   - performance/fast/pedestal 不降档；相机中切全局模式，保持增强到退出后采用最新基础模式；灭屏不保持增强。
   - Scene 有界读回；外部持续抢占时最多两轮纠偏，之后只读记录约束，不进入写入风暴。EAS 写成功与硬件约束分开标注。
   - Scene 守护不可用时由 standalone 兜底；守护/卸载/降级时恢复策略与亲和。
   - 白名单 `config/camera-packages.conf` 优先，缺省为 `bin/camera-packages.conf`；可写 `config/camera-whitelist.enabled=0` 关闭。
3. 四页离线 WebUI（KernelSU/APatch WebUI 打开模块即可）：
   - 概览：全局/实际/前台、六档可观测状态、八核在线与频点、GPU/DDR、RAM/Swap、RSC、电池功率/温度。
   - 调度：四模式、CPU6/7 开关（相机增强中显示忙碌禁止竞争）、重新应用、状态刷新。
   - 应用：枚举/搜索/包名过滤，跟随全局或四模式分应用；原子写入 Scene XML，配置锁、重载、读回与失败回退；不依赖远程资源。
   - 功耗：只读 V/A/W 与放电功率估算；页面可见时最多 60 点；隐藏即停；Canvas 自绘。
   - 注：配色与排版为离线原生实现；深浅色跟随系统/页面设置。无网络请求、无外部字体/图表库。
4. 按需后台功耗记录：
    - 仅点击“开始后台记录”后运行，默认 2 秒，可选 1/2/5 秒；无 wakelock，接受深睡时间缺口，不伪造采样。
   - CSV `/data/local/tmp/hp_scene_power.csv`，最多 7200 点，达到上限截尾，临时文件原子替换；保留 262144 字节日志轮转。
   - stop 保留 CSV；clear 仅停止时可用；跨启动不自动恢复，旧 CSV 仍可读取；同一 boot 异常退出有限退避重启。
   - 待机/功耗显示为“电池端功率估算”，不等同于整机交流墙插功耗；如节点比例与默认 µV/µA 不同，只通过明确配置调整。

【v2.4.1 只读流式架构】
- 本版在 v2.4 调度/相机策略之上，只把 WebUI 读数改为只读流式：页面打开时经官方 `ksu.spawn` 启动只读流，首帧自动完成 `modes-get` 等只读采集，之后由后端按状态变化推送增量帧，减少轮询与首屏等待。调度数值、五档/相机白名单与 22 条线程规则均未改动。
- 首帧 `modes-get` 等只读接口的自动采集语义保持不变；后端快照是权威数据源（含模式元数据与 `modesDigest` 等一致性标识），页面以帧序号丢弃乱序/重复帧，折叠隐藏时才停流。浏览器不支持 `ksu.spawn` 时自动回退到原有 `ksu.exec` 快照轮询（`snapshot`）。
- 客户端每 20 秒续租一次；页面隐藏、崩溃或断连后租约过期（20s）由后端自动清理流进程与临时会话。页面隐藏时主动调用 `stream-abort <ID>`，只终止该次已校验的只读流会话，不写任何调度节点。
- **所有写操作仍只走原有 `ksu.exec` + 白名单命令**（mode-set / core-set / reapply / app-mode-set / app-mode-clear / record-* 等），不引入 `ksu.io`、不新增写入队列/worker、不增加任何网络服务或远程资源。
- 新增内部白名单命令只有 `snapshot`（只读单一快照 JSON）、`stream <PROFILE>`（只读流式会话，逐帧输出那些字段）与 `stream-abort <ID>`（仅中止流会话）；原有 15 个命令保持兼容。三条命令都只读或只中止读流，不能修改硬件策略。
- 后端 `bin/state-snapshot.sh`（只读快照组装器，供 webapi 调用）与前端 `webroot/state-client.js`（连接、帧应用、租约、回退）为本次新增文件；根 `webroot/` 离线资源随 payload 一并校验。流式接口与帧格式细节以 `04_..._WebUI流式数据重构方案.md`“当前口径”为准，原 `ksu.io` 写入队列方案已废弃。

【升级】
- 保留 v2.3 定稿 ZIP、原始 Scene 备份及本次安装前备份；直接覆盖安装 v2.4.1。安装后按 KernelSU「软重启」，重新取得临时 Root 后检查：
  `su -c 'sh /data/adb/hp_scene_n1_live/status.sh'`
  `cat /data/adb/hp_scene_n1_live/state/phase`
  `cat /data/adb/hp_scene_n1_live/state/applied`
- 预期 phase=guarding、applied 尾缀 v2.4.1、payload verified、仅一个 supervisor。若守护未 ready，可使用模块操作按钮或 root 执行 `sh /data/adb/hp_scene_n1_live/bin/controller.sh apply` 触发重应用。
- 普通覆盖升级保留 Scene XML、原有 per-app 配置、原始备份及后台记录请求/CSV；临时 guard/相机仲裁状态会重新建立。

【回滚与卸载】
- 先在 WebUI 停止后台记录（或 root 执行 `sh /data/adb/hp_scene_n1_live/bin/power-recorder.sh stop /data/adb/hp_scene_n1_live/state /data/adb/hp_scene_n1_live`）；卸载流程会同步取消请求并清理 CSV。
- 可用现有 `sh /data/adb/hp_scene_n1_live/bin/restore-original.sh` 停用并恢复原始 Scene 文件/偏好；或保留 v2.3 定稿 ZIP 覆盖回滚，再软重启。v2.4.1 可识别旧版停止信号并先退出相机、停止 recorder、释放硬件快照；若异常再恢复安装前备份的 `powercfg.xml` 并保持原 owner/mode/context。
- 不要在回滚过程中删除唯一的 `original-scene.tar.gz`。
- 卸载：在 Root 管理器卸载，模块清理流程恢复 Scene 备份、sysfs 快照、核心 online 与权限并停止 recorder。安装日志 `/data/local/tmp/hp_scene_n1-install.log`；核心状态文件位于 `/data/adb/hp_scene_n1_live/state/`。

【已实现与待实机确认】
- 已实现策略生成/一致性校验、离线 WebUI、WebAPI 白名单、相机状态机与恢复、recorder 生命周期及主机测试。
- 以下仍需在 X200s 真机确认并留证：实际 sysfs 节点名称/比例与读写权限、Scene WebUI 打开方式、充放电 V/A/W 符号、相机30秒与20次往返、Scene 双向同步、1/2/5秒记录长稳、各模式20分钟 A/B、回滚与软重启自动接管。未做真机验证的项目不得标为已通过。
