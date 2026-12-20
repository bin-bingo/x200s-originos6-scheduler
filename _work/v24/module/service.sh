#!/system/bin/sh
# KernelSU soft-reboot runs service scripts before boot_completed.
# Wait for the boot to finish (cgroup setup ready) before launching.
MODDIR=${0%/*}
i=0
while [ "$(getprop sys.boot_completed)" != 1 ] && [ "$i" -lt 180 ]; do sleep 1; i=$((i+1)); done
sleep 2
exec /system/bin/sh "$MODDIR/bin/launch.sh" "$MODDIR"
