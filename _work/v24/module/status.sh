#!/system/bin/sh
LIVE=/data/adb/hp_scene_n1_live
[ -f "$LIVE/common.sh" ] || { echo 'NOT_INSTALLED';exit 1; }
. "$LIVE/common.sh"
pid=$(cat "$STATE/supervisor.pid" 2>/dev/null)
if owned_pid "$pid" "$LIVE/bin/controller.sh" && kill -0 "$pid" 2>/dev/null;then echo "SUPERVISOR=alive:$pid"
else echo "SUPERVISOR=dead recorded_phase=$(cat "$STATE/phase" 2>/dev/null)";exit 2;fi
echo "PHASE=$(cat "$STATE/phase")"
scene_enabled && echo 'SOURCE_AND_MANIFEST=verified_native_HP' || echo 'SOURCE_AND_MANIFEST=changed_or_disabled'
pidof scene-daemon
native_alive && echo 'NATIVE_ENGINE=alive' || { echo 'NATIVE_ENGINE=missing';exit 3; }
if app_powersave;then echo 'CURRENT_SCOPE=app_powersave';else echo 'CURRENT_SCOPE=other_mode_or_ignored_app';fi
if [ -f "$STATE/guard.error" ];then cat "$STATE/guard.error";echo 'MIRROR=degraded';else echo 'MIRROR=no_recorded_error';fi
if [ -s "$STATE/guard.constraints" ];then
 echo 'CPU_MINIMUM=external_floor_observed; requested and effective values follow'
 cat "$STATE/guard.constraints"
else echo 'CPU_MINIMUM=requested_values_observed';fi
for p in 0 4;do echo "policy$p max=$(cat /sys/devices/system/cpu/cpufreq/policy$p/scaling_max_freq)";done
echo "online=$(cat /sys/devices/system/cpu/online)"
echo "top-app=$(cat /dev/cpuset/top-app/cpus)"
cat /proc/$pid/cgroup
tail -n 15 "$LOG"

printf "NATIVE_MODE=%s\n" "$(cat "$STATE/thread-mode" 2>/dev/null)"
printf "BOOTSTRAP_MODE=%s\n" "$(cat "$STATE/bootstrap-mode" 2>/dev/null)"
printf "EFFECTIVE_MODE=%s\n" "$(hp_effective_mode)"
printf "THREAD_POLICY=%s\n" "$(cat "$STATE/thread-status" 2>/dev/null)"

printf 'FREQUENCY_STATE=%s\n' "$(cat "$STATE/frequency-state" 2>/dev/null)"
printf 'DEVICE=%s OS=%s ANDROID=%s\n' "$(getprop ro.product.model)" "$(getprop ro.vivo.os.build.display.id)" "$(getprop ro.build.version.release)"
printf 'DDR_MIN=%s DDR_CUR=%s\n' "$(cat /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq 2>/dev/null || echo NA)" "$(cat /sys/class/devfreq/mtk-dvfsrc-devfreq/cur_freq 2>/dev/null || echo NA)"
printf 'RSC_BREAK=%s\n' "$(head -n 1 /sys/rsc/fas/fla_break_freq_enable 2>/dev/null || echo NA)"
(cd "$LIVE" && sha256sum -c payload.sha256 >/dev/null) && echo 'RUNTIME_PAYLOAD=verified' || echo 'RUNTIME_PAYLOAD=mismatch'

printf 'CPU6_ONLINE=%s\n' "$(cat /sys/devices/system/cpu/cpu6/online 2>/dev/null)"
printf 'CPU7_ONLINE=%s\n' "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)"
printf 'FOREGROUND_PACKAGE=%s\n' "$(head -n 1 "$STATE/foreground.package" 2>/dev/null || echo unknown)"
printf 'CAMERA_ACTIVE=%s\n' "$(cat "$STATE/camera.active" 2>/dev/null || echo inactive)"
printf 'CAMERA_PACKAGE=%s\n' "$(cat "$STATE/camera.package" 2>/dev/null || echo none)"
printf 'CAMERA_BASE=%s\n' "$(cat "$STATE/camera.base-mode" 2>/dev/null || echo none)"
printf 'CAMERA_CONSTRAINED=%s\n' "$(cat "$STATE/camera.constrained" 2>/dev/null || echo none)"
printf 'CAMERA_EAS_NOTE=%s\n' "$(cat "$STATE/camera.eas-note" 2>/dev/null || echo none)"
printf 'POWER_RECORDER_PID=%s\n' "$(cat "$STATE/power-recorder.pid" 2>/dev/null || echo stopped)"
printf 'POWER_RECORDING_REQUEST=%s\n' "$(cat "$STATE/power-recording.request" 2>/dev/null | tr '\n' ' ' || echo none)"
echo 'CPU6_7_POLICY=install-and-boot initialization only; no online-state guard'
printf 'BACKGROUND=%s\n' "$(cat /dev/cpuset/background/cpus)"
printf 'SYSTEM_BACKGROUND=%s\n' "$(cat /dev/cpuset/system-background/cpus)"

printf 'FOREGROUND=%s\n' "$(cat /dev/cpuset/foreground/cpus)"
printf 'LIMITER_CONFIG='; cat "$SCENE/files/features/limiter.conf"
printf 'INSTALL_ERROR='; cat "$STATE/install.error" 2>/dev/null || echo none
