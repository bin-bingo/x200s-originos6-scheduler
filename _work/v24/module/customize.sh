#!/system/bin/sh
ui_print '====================================='
ui_print '  天玑9400+ X200s OriginOS 6 调度 v2.4.1'
ui_print '  （二改） 小目丁衤当，原作：梨花雨'
ui_print '  二改作者酷安：https://www.coolapk.com/u/4225416'
ui_print '  原作酷安：https://www.coolapk.com/u/25413250'
ui_print '  默认模式：均衡'
ui_print '====================================='
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/bin/hp-affinity" 0 0 0700
set_perm "$MODPATH/bin/hp-eas" 0 0 0700
for hp_runtime in controller.sh launch.sh hardware.sh thread-control.sh metrics.sh webapi.sh app-config.sh power-recorder.sh state-snapshot.sh; do
 [ ! -f "$MODPATH/bin/$hp_runtime" ] || set_perm "$MODPATH/bin/$hp_runtime" 0 0 0755
done
launch_out=$(/system/bin/sh "$MODPATH/bin/launch.sh" "$MODPATH" prepare 2>&1)
launch_rc=$?
if [ "$launch_rc" -ne 0 ]; then
  ui_print "$launch_out"
  abort "运行环境准备失败 (code=$launch_rc)，请截图反馈。"
fi
HP_LIVE=/data/adb/hp_scene_n1_live
HP_TOKEN="$(cat /proc/sys/kernel/random/boot_id).$$.$(date +%s)"
echo "$HP_TOKEN" > "$HP_LIVE/state/install.request" || abort '无法写入安装请求'
touch "$HP_LIVE/state/cores.install.pending" || abort '无法记录核心初始化标记'
HP_BUSYBOX=
for hp_tool in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
 [ ! -x "$hp_tool" ] || { HP_BUSYBOX=$hp_tool; break; }
done
[ -n "$HP_BUSYBOX" ] || abort '需要 KernelSU / APatch / Magisk BusyBox'
"$HP_BUSYBOX" setsid "$HP_BUSYBOX" sh -c '
 for descriptor in /proc/self/fd/*; do
  descriptor=${descriptor##*/}
  case "$descriptor" in 0|1|2|*[!0-9]*) continue ;; esac
  eval "exec ${descriptor}>&-" || exit 125
 done
 exec /system/bin/sh "$@"
' hp-installer-worker "$HP_LIVE/bin/install-worker.sh" "$HP_TOKEN" > /data/local/tmp/hp_scene_n1-install.log 2>&1 < /dev/null &
for hp_wait in 1 2 3; do
 [ "$(cat "$HP_LIVE/state/install.worker.ready" 2>/dev/null)" != "$HP_TOKEN" ] || break
 sleep 1
done
[ "$(cat "$HP_LIVE/state/install.worker.ready" 2>/dev/null)" = "$HP_TOKEN" ] || abort '后台安装进程初始化失败'
ui_print '- 调度部署完成（默认均衡）'
ui_print '- 注意：重启之后才可以打开 WebUI'
ui_print '- （二改） 小目丁衤当，原作：梨花雨'
