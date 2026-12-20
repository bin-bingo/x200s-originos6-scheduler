#!/system/bin/sh
LIVE=/data/adb/hp_scene_n1_live
[ -f "$LIVE/bin/controller.sh" ] || exit 0
for toolbox in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
 [ ! -x "$toolbox" ] || break
done
"$toolbox" setsid "$toolbox" sh -c '
 for descriptor in /proc/self/fd/*; do
  descriptor=${descriptor##*/}
  case "$descriptor" in 0|1|2|*[!0-9]*) continue ;; esac
  eval "exec ${descriptor}>&-" || exit 125
 done
 for node in /sys/fs/cgroup/cgroup.procs /dev/memcg/cgroup.procs; do
  [ ! -w "$node" ] || echo $$ > "$node" || exit 1
 done
 exec /system/bin/sh "$1/bin/controller.sh" clean
' hp-cleanup "$LIVE" > /dev/null 2>&1 < /dev/null &
exit 0
