#!/system/bin/sh
# KernelSU soft-reboot runs service scripts before boot_completed.
# Wait for the boot to finish (cgroup setup ready) before launching.
MODDIR=${0%/*}
i=0
while [ "$(getprop sys.boot_completed)" != 1 ] && [ "$i" -lt 180 ]; do sleep 1; i=$((i+1)); done
sleep 2
# v2.4.2 §13.4 boot guard: increment boot_count BEFORE starting controller.
if [ -f "$MODDIR/bin/v242/bootguard.sh" ]; then sh "$MODDIR/bin/v242/bootguard.sh" begin >/dev/null 2>&1 || :; fi
# F3: managed.flag=0 => do not start controller (it would only idle)。
if [ -f "$MODDIR/config/managed.flag" ] && [ "$(cat "$MODDIR/config/managed.flag" 2>/dev/null)" = 0 ]; then exit 0; fi
exec /system/bin/sh "$MODDIR/bin/launch.sh" "$MODDIR"
