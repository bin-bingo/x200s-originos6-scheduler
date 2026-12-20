#!/system/bin/sh
# Root worker survives force-stopping the Scene app that installed the ZIP.
LIVE=/data/adb/hp_scene_n1_live
STATE=$LIVE/state
TOKEN=$1
for node in /sys/fs/cgroup/cgroup.procs /dev/memcg/cgroup.procs; do
 [ ! -w "$node" ] || echo $$ > "$node" || exit 20
done
[ ! -w /dev/cpuset/system-background/tasks ] || echo $$ > /dev/cpuset/system-background/tasks || exit 21
cat /proc/$$/cgroup > "$STATE/install.worker.cgroup"
if grep -Eq '^[0-9]+::/apps/|^[0-9]+:memory:/apps/' "$STATE/install.worker.cgroup"; then exit 22; fi
[ "$(cat "$STATE/install.request" 2>/dev/null)" = "$TOKEN" ] || exit 0
echo "$TOKEN" > "$STATE/install.worker.ready"
# Let Scene/KernelSU finish their success UI before restarting Scene.
sleep 4
[ "$(cat "$STATE/install.request" 2>/dev/null)" = "$TOKEN" ] || exit 0
for toolbox in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
 [ ! -x "$toolbox" ] || break
done
"$toolbox" setsid /system/bin/sh "$LIVE/bin/controller.sh" start >> /data/local/tmp/hp_scene_n1-install.log 2>&1 < /dev/null &
for tick in $(seq 1 90); do
 [ "$(cat "$STATE/install.request" 2>/dev/null)" = "$TOKEN" ] || exit 0
 phase=$(cat "$STATE/phase" 2>/dev/null)
 case "$phase" in
  guarding)
    if grep -q 'v2.4.1$' "$STATE/applied" && [ ! -e "$STATE/cores.install.pending" ]; then
    echo "$TOKEN" > "$STATE/install.success"
     echo 'LIVE_APPLY_OK v2.4.1; no reboot used; CPU6/7 initialized'
    exit 0
   fi ;;
  failed|failed-isolation)
   echo "$TOKEN phase=$phase" > "$STATE/install.error"
   echo "LIVE_APPLY_FAILED phase=$phase"
   exit 23 ;;
 esac
 sleep 1
done
echo "$TOKEN timeout" > "$STATE/install.error"
echo 'LIVE_APPLY_TIMEOUT; see runtime phase and guard errors'
exit 24
