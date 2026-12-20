#!/system/bin/sh
PATH=/system/bin:/system/xbin:/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH
LIVE=/data/adb/hp_scene_n1_live
MODDIR=$LIVE
STATE=$LIVE/state
SCENE=/data/user/0/com.omarea.vtools
ACTIVE=/data/adb/modules/hp_scene_n1_ps
STAGED=/data/adb/modules_update/hp_scene_n1_ps
LOG=/data/local/tmp/hp_scene_n1-v2400.log
HP_VERSION=v2.4.2
HP_BOOT_ID=$(cat /proc/sys/kernel/random/boot_id)
CONTROL=/sys/rsc/fas/fla_break_freq_enable
. "$LIVE/bin/profile-values.sh"
. "$LIVE/bin/hardware.sh"
. "$LIVE/bin/thread-control.sh"
# v2.4.2 decision chain (F1/F2): loaded AFTER thread-control (it wraps hp_effective_mode reads).
[ ! -f "$LIVE/bin/v242/runtime.sh" ] || . "$LIVE/bin/v242/runtime.sh"

hp_rotate_file() {
 local file=$1 limit=${2:-1048576} bytes
 [ -f "$file" ] || return 0
 bytes=$(wc -c < "$file" 2>/dev/null)
 case "$bytes" in ''|*[!0-9]*) return 0;; esac
 [ "$bytes" -ge "$limit" ] || return 0
 rm -f "$file.1"; mv -f "$file" "$file.1" 2>/dev/null || :; : > "$file"
}
log() {
 hp_rotate_file "$LOG" 1048576
 echo "$(date '+%F %T') $*" >> "$LOG"
}
same_runtime_boot() { [ "$(cat "$STATE/runtime.boot-id" 2>/dev/null)" = "$HP_BOOT_ID" ]; }
runtime_epoch() {
 same_runtime_boot && return 0
 [ ! -L "$STATE/runtime" ] && [ ! -L "$STATE/guard" ] || return 1
 rm -rf "$STATE/runtime" "$STATE/guard"
 rm -f "$STATE/guard.ready" "$STATE/runtime.ready" "$STATE/top-tree.cache" "$STATE/rsc.metadata.ready"
 echo "$HP_BOOT_ID" > "$STATE/runtime.boot-id"
}
hp_busybox() {
 local tool
 for tool in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
  [ -x "$tool" ] && { printf '%s' "$tool"; return 0; }
 done
 command -v busybox 2>/dev/null
}
ipc() {
 local out rc bb
 bb=$(hp_busybox)
 if [ -n "$bb" ]; then
  out=$(exec_clean "$bb" timeout -s KILL 6 /system/bin/cmd "$@" 2>&1);rc=$?
 else
  out=$(exec_clean /system/bin/cmd "$@" 2>&1);rc=$?
 fi
 [ "$rc" = 0 ] || log "IPC failed rc=$rc: $* $out"
 printf '%s\n' "$out";return "$rc"
}
ready() {
 [ "$(getprop sys.boot_completed)" = 1 ] || return 1
 [ "$(getprop sys.user.0.ce_available)" = true ] || head -c 1 "$SCENE/shared_prefs/global.xml" >/dev/null 2>&1
}
# Atomic SharedPreferences edit. Callers use the checked variant for user edits.
pref() {
 local file type key value tmp owner mode
 file=$1;type=$2;key=$3;value=$4
 if [ ! -e "$file" ] && [ "$file" = "$SCENE/shared_prefs/powercfg.xml" ];then
  printf '<?xml version="1.0" encoding="utf-8"?>\n<map>\n</map>\n' > "$file" || return 1
  chown "$(stat -c '%u:%g' "$SCENE")" "$file";chmod 660 "$file"
 fi
 [ -f "$file" ] && [ ! -L "$file" ] || return 1
 tmp=$file.hp-new.$$
 [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || return 1
 owner=$(stat -c '%u:%g' "$file");mode=$(stat -c '%a' "$file")
 awk -v type="$type" -v key="$key" -v value="$value" -f "$LIVE/bin/prefs.awk" "$file" > "$tmp" &&
  grep -q '</map>' "$tmp" && chown "$owner" "$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp";return 1; }
 restorecon "$file" >/dev/null 2>&1 || :
 rm -f "$file.bak"
}
# Compare source hash again immediately before rename; on an external Scene edit
# regenerate from the newer XML once instead of overwriting that edit.
hp_pref_checked() {
 local file action key value tmp owner mode before now rebuilt
 file=$1; action=$2; key=$3; value=$4
 [ -f "$file" ] && [ ! -L "$file" ] || return 1
 owner=$(stat -c '%u:%g' "$file"); mode=$(stat -c '%a' "$file")
 before=$(sha256sum "$file" | awk '{print $1}') || return 1
 for rebuilt in 0 1 2; do
  tmp=$file.hp-checked.$$
  [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || return 1
  awk -v type="$action" -v key="$key" -v value="$value" -f "$LIVE/bin/prefs.awk" "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  grep -q '</map>' "$tmp" || { rm -f "$tmp"; return 1; }
  now=$(sha256sum "$file" | awk '{print $1}') || { rm -f "$tmp"; return 1; }
  [ "$now" = "$before" ] || { rm -f "$tmp"; before=$now; continue; }
  chown "$owner" "$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  restorecon "$file" >/dev/null 2>&1 || :
  rm -f "$file.bak"
  echo "$(sha256sum "$file" | awk '{print $1}')" > "$STATE/config.target-hash" 2>/dev/null || :
  return 0
 done
 return 1
}
hp_now_ms() {
 local n
 n=$(date +%s%3N 2>/dev/null)
 case "$n" in ''|*[!0-9]*) n=$(( $(date +%s) * 1000 ));; esac
 echo "$n"
}
owned_pid() {
 local bb
 bb=$(hp_busybox)
 [ "$1" -gt 1 ] 2>/dev/null && [ -r "/proc/$1/cmdline" ] || return 1
 if [ -n "$bb" ]; then
  "$bb" head -c 4096 "/proc/$1/cmdline" 2>/dev/null |
   "$bb" tr '\000' '\n' | "$bb" grep -qxF "$2"
 else
  head -c 4096 "/proc/$1/cmdline" 2>/dev/null |
   tr '\000' '\n' | grep -qxF "$2"
 fi
}
stop_legacy() {
 local pid path pidfile
 for pidfile in /data/adb/hp_scene_n1/safe_guard.pid /data/adb/hp_scene_n1.boot.lock/pid;do
  [ -r "$pidfile" ] || continue
  read pid < "$pidfile"
  [ "$pid" != $$ ] || continue
  for path in "$ACTIVE/service.sh" "$STAGED/service.sh" /data/adb/hp_scene_n1_recovery/worker.sh /data/adb/modules/hp_scene_n1_ps/uninstall_now.sh;do
   owned_pid "$pid" "$path" && kill -KILL "$pid" 2>/dev/null
  done
 done
 return 0
}
scene_start_silent() {
 ipc activity start-foreground-service --user 0 -n com.omarea.vtools/.services.KeepAliveService >/dev/null ||
  ipc activity start-service --user 0 -n com.omarea.vtools/.services.KeepAliveService >/dev/null
}
scene_stop() {
 local pid exe
 ipc activity force-stop --user 0 com.omarea.vtools >/dev/null || return 1
 for pid in $(pidof scene-daemon 2>/dev/null);do
  exe=$(readlink "/proc/$pid/exe")
  case "$exe" in "$SCENE/files/scene-daemon"|"$SCENE/files/scene-daemon (deleted)") kill -KILL "$pid" 2>/dev/null ;; esac
 done
}
accessibility() {
 local services other item
 services=$(ipc settings --user 0 get secure enabled_accessibility_services) || return 1
 other=
 for item in $(echo "$services" | tr ':' ' ');do
  case "$item" in null|com.omarea.vtools/.AccessibilitySceneMode|com.omarea.vtools/com.omarea.vtools.AccessibilitySceneMode) continue ;; esac
  other=${other:+$other:}$item
 done
 [ "$1" != on ] || other=${other:+$other:}com.omarea.vtools/com.omarea.vtools.AccessibilitySceneMode
 if [ -n "$other" ];then ipc settings --user 0 put secure enabled_accessibility_services "$other" >/dev/null
 else ipc settings --user 0 delete secure enabled_accessibility_services >/dev/null;fi
 [ "$1" != on ] || ipc settings --user 0 put secure accessibility_enabled 1 >/dev/null
}
snapshot_live() {
 local node
 runtime_epoch || return 1
 mkdir -p "$STATE/runtime"; [ -f "$STATE/runtime/nodes" ] || : > "$STATE/runtime/nodes"
  # Capture online and cluster topology before touching any CPU: powersave and
  # single-core switches change cpu6/7 online plus cpu4/7 core_ctl state.
  for node in /sys/devices/system/cpu/cpu[234567]/online /sys/devices/system/cpu/cpu[47]/core_ctl/enable /sys/devices/system/cpu/cpu[47]/core_ctl/min_cpus /sys/devices/system/cpu/cpu[47]/core_ctl/max_cpus;do snapshot_node "$node" || return 1;done
  for node in /sys/devices/system/cpu/cpu[2345]/online;do set_node "$node" 1 || return 1;done
 for node in /sys/devices/system/cpu/cpufreq/policy*/sugov_ext/up_rate_limit_us /sys/devices/system/cpu/cpufreq/policy*/sugov_ext/down_rate_limit_us /sys/devices/system/cpu/cpufreq/policy*/scaling_min_freq /sys/devices/system/cpu/cpufreq/policy*/scaling_max_freq /sys/devices/system/cpu/cpu[2345]/online /sys/devices/system/cpu/cpu4/core_ctl/max_cpus /sys/devices/system/cpu/cpu7/core_ctl/max_cpus /sys/kernel/ged/hal/custom_upbound_gpu_freq /sys/kernel/ged/hal/custom_boost_gpu_freq /sys/kernel/ged/hal/lowpwr_mode /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq /sys/class/devfreq/mtk-dvfsrc-devfreq/max_freq /dev/cpuset/foreground/cpus /dev/cpuset/system-background/cpus /dev/cpuset/background/cpus;do snapshot_node "$node" || return 1;done
 find /dev/cpuset/top-app -type f -name cpus > "$STATE/top-before-apply" || return 1
 while IFS= read -r node;do snapshot_node "$node" || return 1;done < "$STATE/top-before-apply"
 guard_snapshot || return 1
 touch "$STATE/runtime.ready"
}
set_node() { [ ! -f "$1" ] || { chmod u+w "$1" && echo "$2" > "$1"; }; }
scene_enabled() {
 grep -q 'name="dynamic_control" value="true"' "$SCENE/shared_prefs/global.xml" &&
  grep -q 'SOURCE_SCENE_ONLINE' "$SCENE/shared_prefs/global.xml" &&
  cmp -s "$LIVE/pack/manifest.json" "$SCENE/files/manifest.json"
}
native_alive() {
 local p exe
 for p in $(pidof scene-daemon 2>/dev/null);do
  exe=$(readlink "/proc/$p/exe" 2>/dev/null)
  [ "$exe" = "$SCENE/files/scene-daemon" ] || continue
  [ "$(awk '/^Uid:/{print $2}' /proc/$p/status)" != 0 ] || return 0
 done
 return 1
}

# ---------- Scene XML is the global-mode truth; mirrors are never read first ----------
hp_xml_mode() {
 local file=$1 key=$2
 [ -r "$file" ] || return 0
 awk -v key="$key" '
  index($0,"name=\"" key "\"") && $0 ~ /<string[[:space:]]/ {
   s=$0; sub(/^.*<string[^>]*>/,"",s); sub(/<.*$/,"",s); gsub(/^[[:space:]]+|[[:space:]]+$/,"",s);
   if (s ~ /^(powersave|balance|performance|fast|pedestal)$/) { print s; exit }
  }' "$file"
}
hp_get_mode() {
 local m=""
 if [ -r "$SCENE/shared_prefs/powercfg.xml" ]; then
  m=$(hp_xml_mode "$SCENE/shared_prefs/powercfg.xml" '*')
 fi
 if [ -z "$m" ]; then
  m=$(cat /data/local/tmp/hp_scene_mode 2>/dev/null)
 fi
 if [ -z "$m" ]; then
  m=$(cat "$STATE/current-mode" 2>/dev/null)
 fi
 case "$m" in
  powersave|balance|performance|fast|pedestal) echo "$m" ;;
  *) echo balance ;;
 esac
}
hp_resolve_mode_for_foreground() {
 local pkg=${1:-} comp=${2:-} m
 if [ -r "$SCENE/shared_prefs/powercfg.xml" ]; then
  if [ -n "$comp" ]; then m=$(hp_xml_mode "$SCENE/shared_prefs/powercfg.xml" "$comp"); [ -z "$m" ] || { echo "$m";return 0; }; fi
  if [ -n "$pkg" ]; then m=$(hp_xml_mode "$SCENE/shared_prefs/powercfg.xml" "$pkg"); [ -z "$m" ] || { echo "$m";return 0; }; fi
  m=$(hp_xml_mode "$SCENE/shared_prefs/powercfg.xml" '*'); [ -z "$m" ] || { echo "$m";return 0; }
 fi
 hp_get_mode
}
hp_screen_off() {
 local b v saw_zero=0 wake bb
 for b in /sys/class/backlight/panel0-backlight/brightness /sys/class/backlight/*/brightness /sys/class/leds/lcd-backlight/brightness; do
  [ -r "$b" ] || continue
  read v < "$b" 2>/dev/null || continue
  case "$v" in ''|*[!0-9]*) continue ;; esac
  [ "$v" -eq 0 ] || return 1
  saw_zero=1
 done
 # Some vivo builds leave the MTK leds brightness node at 0 while the
 # panel is on.  A zero sysfs value is therefore only a hint; confirm
 # with PowerManager before entering the inactive screen-off state.
 [ "$saw_zero" = 1 ] || return 1
 bb=$(hp_busybox)
 if [ -n "$bb" ]; then
  wake=$(exec_clean "$bb" timeout -s KILL 0.75 dumpsys power 2>/dev/null | awk '/mWakefulness=/{print;exit}')
 else
  wake=$(exec_clean timeout -s KILL 0.75 dumpsys power 2>/dev/null | awk '/mWakefulness=/{print;exit}')
 fi
 case "$wake" in
  *mWakefulness=Awake*) return 1 ;;
  *mWakefulness=*) return 0 ;;
 esac
 # Unknown/timeout must not pin an awake device to inactive frequencies.
 return 1
}

# ---------- Foreground resolver: bounded dumpsys, short cache, last stable kept ----------
HP_FG_PACKAGE=""; HP_FG_COMPONENT=""
hp_foreground_refresh() {
 local out now ts cached_pkg cached_comp bb
 now=$(hp_now_ms)
 hp_rotate_file "$STATE/foreground.package" 4096
 cached_pkg=; [ ! -r "$STATE/foreground.package" ] || cached_pkg=$(head -n 1 "$STATE/foreground.package" 2>/dev/null)
 cached_comp=; [ ! -r "$STATE/foreground.component" ] || cached_comp=$(head -n 1 "$STATE/foreground.component" 2>/dev/null)
 ts=0; [ ! -r "$STATE/foreground.at" ] || read ts < "$STATE/foreground.at"
 case "$ts" in ''|*[!0-9]*) ts=0;; esac
 if [ "${1:-0}" != force ] && [ $((now-ts)) -ge 0 ] && [ $((now-ts)) -lt 450 ]; then
  HP_FG_PACKAGE=$cached_pkg; HP_FG_COMPONENT=$cached_comp
  [ -n "$cached_pkg" ]; return $?
 fi
 bb=$(hp_busybox)
 if [ -n "$bb" ]; then
  out=$(exec_clean "$bb" timeout -s KILL 0.75 /system/bin/dumpsys activity activities 2>/dev/null)
 else
  out=$(exec_clean timeout -s KILL 0.75 /system/bin/dumpsys activity activities 2>/dev/null)
 fi
 local parsed pkg comp
 parsed=$(printf '%s\n' "$out" | awk '
  /(topResumedActivity|ResumedActivity):/ {
   for(i=1;i<=NF;i++) if($i ~ /^ActivityRecord\{/){
    for(j=i+1;j<=NF;j++) if($j ~ /^u[0-9]+$/ && j<NF){
     c=$(j+1); gsub(/["\047]/,"",c); split(c,a,"/");
     if(a[1] ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/){ print c; print a[1]; exit }
    }
   }
  }' | head -n 2)
 comp=$(printf '%s\n' "$parsed" | sed -n '1p')
 pkg=$(printf '%s\n' "$parsed" | sed -n '2p')
 echo "$now" > "$STATE/foreground.at"
 if [ -n "$pkg" ]; then
  printf '%s\n' "$pkg" > "$STATE/foreground.package.tmp" && mv -f "$STATE/foreground.package.tmp" "$STATE/foreground.package"
  printf '%s\n' "$comp" > "$STATE/foreground.component.tmp" && mv -f "$STATE/foreground.component.tmp" "$STATE/foreground.component"
  chmod 600 "$STATE/foreground.package" "$STATE/foreground.component" 2>/dev/null || :
  HP_FG_PACKAGE=$pkg; HP_FG_COMPONENT=$comp; return 0
 fi
 HP_FG_PACKAGE=""; HP_FG_COMPONENT=""; return 1
}
hp_foreground_package() {
 hp_foreground_refresh 0
 printf '%s\n' "$HP_FG_PACKAGE"
}
hp_foreground_component() {
 local _fg
 _fg=$(hp_foreground_package) >/dev/null 2>&1 || :
 hp_foreground_refresh 0
 printf '%s\n' "$HP_FG_COMPONENT"
}

# ---------- Camera scope, whitelist, lease and debounce ----------
hp_camera_whitelist_enabled() {
 local val
 val=$(head -n 1 "$LIVE/config/camera-whitelist.enabled" 2>/dev/null)
 case "$val" in 0|false|off|disabled) return 1;; esac
 return 0
}
hp_camera_package_list() {
 local f found=0 line
 hp_camera_whitelist_enabled || return 0
 for f in "$LIVE/config/camera-packages.conf" "$LIVE/bin/camera-packages.conf"; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  while IFS= read -r line || [ -n "$line" ]; do
   line=${line%%#*}; line=$(printf '%s' "$line" | tr -d ' \r\t')
   case "$line" in ''|*[!A-Za-z0-9_.]*) continue;; esac
   printf '%s\n' "$line"; found=1
  done < "$f"
  [ "$found" = 0 ] || return 0
 done
 return 0
}
hp_is_camera_package() {
 local pkg=$1
 [ -n "$pkg" ] || return 1
 case "$pkg" in *[!A-Za-z0-9_.]*) return 1;; esac
 hp_camera_package_list | grep -qxF "$pkg"
}
hp_camera_overlay_package() {
 case "$1" in
  com.android.systemui|com.android.permissioncontroller|com.google.android.permissioncontroller|com.android.packageinstaller|com.google.android.packageinstaller|com.vivo.permissionmanager|com.iqoo.secure) return 0;;
 esac
 return 1
}
hp_camera_home_package() {
 case "$1" in
  com.bbk.launcher2|com.bbk.launcher|com.android.launcher|com.android.launcher3|com.vivo.launcher|com.origin.launcher) return 0;;
 esac
 return 1
}
hp_camera_cancel_lease() {
 rm -f "$STATE/camera.lease" "$STATE/camera.active" "$STATE/camera.eas-applied" "$STATE/camera.repair-limit" "$STATE/camera.constrained" "$STATE/camera.ordinary-since" "$STATE/camera.arbitrating" "$STATE/camera.guard-log.at" 2>/dev/null || :
}
hp_camera_lease_value() {
 local lease expiry pkg now
 [ -r "$STATE/camera.lease" ] || return 1
 read expiry pkg < "$STATE/camera.lease"
 case "$expiry" in ''|*[!0-9]*) return 1;; esac
 now=$(hp_now_ms)
 [ "$now" -lt "$expiry" ] || return 1
 echo "$expiry $pkg"
}
hp_camera_lease_active() { hp_camera_lease_value >/dev/null 2>&1; }
hp_camera_lease_tick() {
 local pkg=${1:-} now expiry lease_pkg held=0 since elapsed base comp
 now=$(hp_now_ms)
 if hp_screen_off; then hp_camera_cancel_lease; return 1; fi
 [ -n "$pkg" ] || pkg=$(hp_foreground_package)
 if hp_is_camera_package "$pkg"; then
  comp=$(head -n 1 "$STATE/foreground.component" 2>/dev/null)
  case "$comp" in "$pkg"/*) ;; *) comp=;; esac
  base=$(hp_resolve_mode_for_foreground "$pkg" "$comp")
  # Ordinary global modes do not start camera boost. Once camera has started
  # under powersave/balance it is sticky across a global-mode change until
  # the whitelist is actually left (section 7.5).
  case "$base" in
   powersave|balance) ;;
   *) hp_camera_lease_active || return 1 ;;
  esac
  mkdir -p "$STATE" || return 1
  printf '%s %s\n' "$((now+800))" "$pkg" > "$STATE/camera.lease.tmp" && mv -f "$STATE/camera.lease.tmp" "$STATE/camera.lease" || return 1
  printf '%s\n' "$base" > "$STATE/camera.base-mode" || return 1
  printf '%s\n' "$pkg" > "$STATE/camera.package" || return 1
  printf '%s\n' "$pkg" > "$STATE/camera.active" || return 1
  chmod 600 "$STATE/camera.lease" "$STATE/camera.base-mode" "$STATE/camera.package" "$STATE/camera.active" 2>/dev/null || :
  rm -f "$STATE/camera.ordinary-since"
  return 0
 fi
 expiry=; lease_pkg=
 [ -r "$STATE/camera.lease" ] && read expiry lease_pkg < "$STATE/camera.lease"
 case "$expiry" in ''|*[!0-9]*) hp_camera_cancel_lease; return 1;; esac
 [ "$now" -lt "$expiry" ] && held=1
 if [ "$held" = 0 ]; then hp_camera_cancel_lease; return 1; fi
 # A permission dialog / share sheet may hold only an already-existing lease.
 if hp_camera_overlay_package "$pkg"; then
  return 0
 fi
 # Launcher is an explicit leave: cancel immediately.
 if hp_camera_home_package "$pkg"; then hp_camera_cancel_lease; return 1; fi
 # Ordinary app: 500-800ms continuous confirmation (650ms) before release.
 since=0; [ ! -r "$STATE/camera.ordinary-since" ] || read since < "$STATE/camera.ordinary-since"
 case "$since" in ''|*[!0-9]*) since=0;; esac
 [ "$since" -gt 0 ] || { since=$now; echo "$since" > "$STATE/camera.ordinary-since"; }
 elapsed=$((now-since))
 if [ "$elapsed" -ge 650 ]; then hp_camera_cancel_lease; return 1; fi
 return 0
}
hp_effective_scope_wants_camera() {
 local lease expiry pkg base
 expiry=; pkg=; [ -r "$STATE/camera.lease" ] && read expiry pkg < "$STATE/camera.lease" || return 1
 hp_camera_lease_active || return 1
 [ -n "$pkg" ] || return 1
 hp_is_camera_package "$pkg"
}

# ---------- Standalone inactive and hardware policy ----------
hp_apply_inactive() {
 local cpu idx lo hi node base gpu=42 ddr fg_cpus top_cpus group wanted
 base=$(cat "$STATE/camera.base-mode" 2>/dev/null)
 [ -n "$base" ] || base=$(hp_get_mode)
 hp_camera_cancel_lease
 hp_threads_release >/dev/null 2>&1 || :
 hp_sync_cores_for_mode "$base" 1 || :
 rsc_direct || :
 idx=0
 for cpu in 0 4 7; do
  if [ "$base" = balance ]; then
   case "$idx" in
    0) lo=339000; hi=1800000;; 1) lo=622000; hi=1900000;; 2) lo=798000; hi=1800000;;
   esac
  else
   eval "lo=\$HP_INACTIVE_MIN_$idx; hi=\$HP_INACTIVE_MAX_$idx"
  fi
  node=/sys/devices/system/cpu/cpufreq/policy$cpu
  if [ "$cpu" = 7 ] && [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" = 0 ]; then
   idx=$((idx+1)); continue
  fi
  [ ! -f "$node/scaling_min_freq" ] || guard_value "$node/scaling_min_freq" "$lo" minimum "$hi" || :
  [ ! -f "$node/scaling_max_freq" ] || guard_value "$node/scaling_max_freq" "$hi" || :
  [ ! -f "$node/sugov_ext/up_rate_limit_us" ] || guard_value "$node/sugov_ext/up_rate_limit_us" 1000 || :
  [ ! -f "$node/sugov_ext/down_rate_limit_us" ] || guard_value "$node/sugov_ext/down_rate_limit_us" 4000 || :
  idx=$((idx+1))
 done
 [ -z "${HP_INACTIVE_GPU:-}" ] || gpu=$HP_INACTIVE_GPU
 [ ! -f /sys/kernel/ged/hal/custom_upbound_gpu_freq ] || guard_value /sys/kernel/ged/hal/custom_upbound_gpu_freq "$gpu" || :
 ddr=${HP_INACTIVE_DDR:-754000000}
 [ ! -f /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq ] || guard_value /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq "$(hp_snap_ddr "$ddr" | awk '{print $1}')" || :
 case "$base" in
  powersave) fg_cpus=0-5; top_cpus=0-5,7;;
  *) fg_cpus=0-7; top_cpus=0-7;;
 esac
 scene_top_tree "$top_cpus" || :
 for group in background system-background foreground; do
  case "$group" in
   background) wanted=$HP_BACKGROUND;;
   system-background) wanted=$HP_SYSTEM_BACKGROUND;;
   foreground) wanted=$fg_cpus;;
  esac
  guard_value "/dev/cpuset/$group/cpus" "$wanted" || :
 done
 echo "${base}:inactive" > "$STATE/frequency-state"
 echo "${base}:inactive" > "$STATE/thread-mode"
 echo "${base}:inactive standalone-managed" > "$STATE/thread-status"
}
hp_recorder_reconcile() {
 [ -f "$LIVE/bin/power-recorder.sh" ] || return 0
 /system/bin/sh "$LIVE/bin/power-recorder.sh" reconcile "$STATE" "$LIVE" >> "$STATE/recorder-reconcile.log" 2>&1 || :
 hp_rotate_file "$STATE/recorder-reconcile.log" 262144
}
hp_cancel_recorder() {
 [ -f "$LIVE/bin/power-recorder.sh" ] || return 0
 /system/bin/sh "$LIVE/bin/power-recorder.sh" cancel "$STATE" "$LIVE" >/dev/null 2>&1
}
hp_sync_state_file() {
 local m="${1:-$(hp_get_mode)}"
 mkdir -p "$STATE" /data/local/tmp
 echo "$m" > "$STATE/current-mode"
 echo "$m" > "$STATE/global-mode"
 echo "$m" > "/data/local/tmp/hp_scene_mode"
 chmod 666 "/data/local/tmp/hp_scene_mode" 2>/dev/null || :
 restorecon "/data/local/tmp/hp_scene_mode" >/dev/null 2>&1 || :
}
hp_install_outside_vtools() {
 local cur
 cur=$(hp_get_mode)
 hp_sync_state_file "$cur"
 cat > /data/powercfg.json <<'EOF'
{
    "name": "天玑9400+ X200s OriginOS 6调度（小目丁衤当二改）",
    "author": "小目丁衤当",
    "authorUrl": "https://www.coolapk.com/u/4225416",
    "originalAuthor": "梨花雨",
    "originalAuthorUrl": "https://www.coolapk.com/u/25413250",
    "credit": "（二改） 小目丁衤当，原作：梨花雨",
    "version": "v2.4.1",
    "versionCode": 461,
    "features": {"strict": true, "pedestal": true},
    "state": "/data/local/tmp/hp_scene_mode",
    "entry": "/data/powercfg.sh",
    "projectUrl": "https://www.coolapk.com/u/4225416"
}
EOF
 chown 0:0 /data/powercfg.json 2>/dev/null || :
 chmod 644 /data/powercfg.json
 cp -f "$LIVE/pack/powercfg_outside.sh" /data/powercfg.sh
 chown 0:0 /data/powercfg.sh 2>/dev/null || :
 chmod 755 /data/powercfg.sh
 if [ -d "$SCENE/files" ]; then cp -f /data/powercfg.sh "$SCENE/files/powercfg.sh" 2>/dev/null || :; chmod 755 "$SCENE/files/powercfg.sh" 2>/dev/null || :; restorecon "$SCENE/files/powercfg.sh" >/dev/null 2>&1 || :; fi
 restorecon /data/powercfg.json /data/powercfg.sh "/data/local/tmp/hp_scene_mode" >/dev/null 2>&1 || :
}
hp_unlock_core_nodes() {
 local f
 for f in /sys/devices/system/cpu/cpu4/core_ctl/enable /sys/devices/system/cpu/cpu4/core_ctl/min_cpus /sys/devices/system/cpu/cpu4/core_ctl/max_cpus /sys/devices/system/cpu/cpu7/core_ctl/enable /sys/devices/system/cpu/cpu7/core_ctl/min_cpus /sys/devices/system/cpu/cpu7/core_ctl/max_cpus /sys/devices/system/cpu/cpu6/online /sys/devices/system/cpu/cpu7/online; do
  [ ! -f "$f" ] || chmod 644 "$f" 2>/dev/null || :
 done
}
hp_set_single_core() {
 local cpu=$1 val=$2 node=/sys/devices/system/cpu/cpu$1/online
 hp_unlock_core_nodes
 if [ "$cpu" = 7 ]; then
  if [ "$val" = 0 ]; then
   [ ! -f /sys/devices/system/cpu/cpu7/core_ctl/enable ] || echo 0 > /sys/devices/system/cpu/cpu7/core_ctl/enable 2>/dev/null || :
   [ ! -f /sys/devices/system/cpu/cpu7/core_ctl/min_cpus ] || echo 0 > /sys/devices/system/cpu/cpu7/core_ctl/min_cpus 2>/dev/null || :
   [ ! -f /sys/devices/system/cpu/cpu7/core_ctl/max_cpus ] || echo 0 > /sys/devices/system/cpu/cpu7/core_ctl/max_cpus 2>/dev/null || :
  else [ ! -f /sys/devices/system/cpu/cpu7/core_ctl/max_cpus ] || echo 1 > /sys/devices/system/cpu/cpu7/core_ctl/max_cpus 2>/dev/null || :; fi
 elif [ "$cpu" = 6 ]; then
  if [ "$val" = 0 ]; then
   [ ! -f /sys/devices/system/cpu/cpu4/core_ctl/enable ] || echo 0 > /sys/devices/system/cpu/cpu4/core_ctl/enable 2>/dev/null || :
   [ ! -f /sys/devices/system/cpu/cpu4/core_ctl/min_cpus ] || echo 2 > /sys/devices/system/cpu/cpu4/core_ctl/min_cpus 2>/dev/null || :
   [ ! -f /sys/devices/system/cpu/cpu4/core_ctl/max_cpus ] || echo 2 > /sys/devices/system/cpu/cpu4/core_ctl/max_cpus 2>/dev/null || :
  else [ ! -f /sys/devices/system/cpu/cpu4/core_ctl/max_cpus ] || echo 3 > /sys/devices/system/cpu/cpu4/core_ctl/max_cpus 2>/dev/null || :; fi
 fi
 [ -f "$node" ] || return 0
 echo "$val" > "$node" 2>/dev/null || { sleep 0.1; echo "$val" > "$node" 2>/dev/null; }
 local rc=$?
 if [ "$cpu" = 6 ] && [ "$val" = 1 ]; then [ ! -f /sys/devices/system/cpu/cpu4/core_ctl/enable ] || echo 1 > /sys/devices/system/cpu/cpu4/core_ctl/enable 2>/dev/null || :
 elif [ "$cpu" = 7 ] && [ "$val" = 1 ]; then [ ! -f /sys/devices/system/cpu/cpu7/core_ctl/enable ] || echo 1 > /sys/devices/system/cpu/cpu7/core_ctl/enable 2>/dev/null || :; fi
 return "$rc"
}
hp_sync_cores_for_mode() {
 local m="${1:-balance}" force="${2:-0}" prev
 prev=$(cat "$STATE/last-core-mode" 2>/dev/null)
 [ "$force" = 1 ] || [ "$m" != "$prev" ] || return 0
 if [ "$m" = powersave ]; then hp_set_single_core 6 0 || :; hp_set_single_core 7 1 || :
 else hp_set_single_core 6 1 || :; hp_set_single_core 7 1 || :; fi
 echo "$m" > "$STATE/last-core-mode"
}
# Ceiling above the highest real DDR tier clamps instead of wrapping to minimum.
hp_snap_ddr() {
 local target=$1 avail f best="" max=""
 avail=$(cat /sys/class/devfreq/mtk-dvfsrc-devfreq/available_frequencies 2>/dev/null)
 if [ -z "$avail" ]; then echo "$target unavailable"; return 0; fi
 for f in $avail; do
  case "$f" in ''|*[!0-9]*) continue;; esac
  { [ -z "$max" ] || [ "$f" -gt "$max" ]; } && max=$f
  if [ "$f" -ge "$target" ] && { [ -z "$best" ] || [ "$f" -lt "$best" ]; }; then best=$f; fi
 done
 if [ -z "$max" ]; then echo "$target unavailable"; return 0; fi
 if [ -z "$best" ] || [ "$target" -gt "$max" ]; then echo "$max constrained"; return 0; fi
 echo "$best"
}

# ---------- Camera guard: fixed policy, read-back, at most two correction passes ----------
hp_camera_first_int() {
 local node=$1 raw token
 [ -r "$node" ] || return 1
 read raw < "$node" || return 1
 for token in $raw; do case "$token" in *[!0-9-]*) continue;; esac; echo "$token"; return 0; done
 return 1
}
hp_camera_write_value() {
 local node=$1 want=$2 actual
 [ -r "$node" ] || return 1
 actual=$(hp_camera_first_int "$node") || return 1
 [ "$actual" != "$want" ] || return 0
 chmod u+w "$node" 2>/dev/null || return 1
 echo "$want" > "$node" 2>/dev/null || return 1
 actual=$(hp_camera_first_int "$node") || return 1
 [ "$actual" = "$want" ]
}
hp_camera_guard_impl() {
 local allow_pass=${1:-1} key pass=0 repairs=0 fail="" idx cpu p minnode maxnode lo hi maxwant actual minv maxv node wanted ddr gpu top
 local old_fail="" failure_changed=0 logged_at=0 now_ms
 local record=${2:-1}
 local expiry lpkg; expiry=;lpkg=; [ -r "$STATE/camera.lease" ] && read expiry lpkg < "$STATE/camera.lease"
 local base pkg; base=$(cat "$STATE/camera.base-mode" 2>/dev/null); pkg=$(cat "$STATE/camera.package" 2>/dev/null)
 key="$HP_BOOT_ID|$base|$pkg"
 if [ -r "$STATE/camera.repair-limit" ] && [ "$(cat "$STATE/camera.repair-limit" 2>/dev/null)" = "$key" ]; then allow_pass=0; fi
 while :; do
  fail=""
  if [ "$allow_pass" = 1 ]; then
   [ "$(cat /sys/devices/system/cpu/cpu6/online 2>/dev/null)" = 1 ] || hp_set_single_core 6 1 || :
   [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" = 1 ] || hp_set_single_core 7 1 || :
   hp_camera_write_value /sys/devices/system/cpu/cpu4/core_ctl/max_cpus 3 || :
   hp_camera_write_value /sys/devices/system/cpu/cpu7/core_ctl/max_cpus 1 || :
  fi
  [ "$(cat /sys/devices/system/cpu/cpu6/online 2>/dev/null)" = 1 ] || fail="$fail cpu6_online=$(cat /sys/devices/system/cpu/cpu6/online 2>/dev/null)"
  [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" = 1 ] || fail="$fail cpu7_online=$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)"
  for pair in "/sys/devices/system/cpu/cpu4/core_ctl/max_cpus 3" "/sys/devices/system/cpu/cpu7/core_ctl/max_cpus 1"; do
   set -- $pair; actual=$(hp_camera_first_int "$1" 2>/dev/null); [ "$actual" = "$2" ] || fail="$fail ${1##*/}=$actual/$2"
  done
  idx=0
  for cpu in 0 4 7; do
   eval "lo=\$HP_CAMERA_MIN_$idx; hi=\$HP_CAMERA_MAX_$idx"
   p=/sys/devices/system/cpu/cpufreq/policy$cpu; minnode=$p/scaling_min_freq; maxnode=$p/scaling_max_freq
   [ -r "$minnode" ] && [ -r "$maxnode" ] || { fail="$fail policy$cpu=missing"; idx=$((idx+1)); continue; }
   minv=$(head -n 1 "$minnode" 2>/dev/null); maxv=$(head -n 1 "$maxnode" 2>/dev/null)
   if [ "$allow_pass" = 1 ]; then
    # Conflict first: never lower max under a higher min. Raise max first when boosting.
    if [ -n "$minv" ] && [ "$minv" -gt "$hi" ] 2>/dev/null; then hp_camera_write_value "$minnode" "$lo" || :; hp_camera_write_value "$maxnode" "$hi" || :
    elif [ -n "$maxv" ] && [ "$maxv" -lt "$hi" ] 2>/dev/null; then hp_camera_write_value "$maxnode" "$hi" || :; hp_camera_write_value "$minnode" "$lo" || :
    else
     if [ -n "$maxv" ] && [ "$maxv" != "$hi" ]; then hp_camera_write_value "$maxnode" "$hi" || :; fi
     if [ -n "$minv" ] && [ "$minv" -lt "$lo" ] 2>/dev/null; then hp_camera_write_value "$minnode" "$lo" || :; fi
    fi
    minv=$(head -n 1 "$minnode" 2>/dev/null); maxv=$(head -n 1 "$maxnode" 2>/dev/null)
   fi
   if [ -z "$minv" ] || [ -z "$maxv" ]; then
    fail="$fail policy${cpu}_freq=missing"
   else
    case "$minv:$maxv" in *[!0-9:]*) fail="$fail policy${cpu}_freq=invalid";; *)
     [ "$minv" -ge "$lo" ] 2>/dev/null && [ "$minv" -le "$hi" ] 2>/dev/null || fail="$fail policy${cpu}_min=$minv/want>=${lo}<=${hi}"
     [ "$maxv" = "$hi" ] || fail="$fail policy${cpu}_max=$maxv/$hi";; esac
   fi
   idx=$((idx+1))
  done
  actual=$(hp_camera_first_int /sys/kernel/ged/hal/custom_upbound_gpu_freq 2>/dev/null)
  if [ "$allow_pass" = 1 ] && [ "$actual" != "$HP_CAMERA_GPU_INDEX" ]; then hp_camera_write_value /sys/kernel/ged/hal/custom_upbound_gpu_freq "$HP_CAMERA_GPU_INDEX" || :; actual=$(hp_camera_first_int /sys/kernel/ged/hal/custom_upbound_gpu_freq 2>/dev/null); fi
  [ "$actual" = "$HP_CAMERA_GPU_INDEX" ] || fail="$fail gpu=$actual/$HP_CAMERA_GPU_INDEX"
  ddr=$(hp_snap_ddr "$HP_CAMERA_DDR"); ddr=${ddr%% *}
  actual=$(hp_camera_first_int /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq 2>/dev/null)
  if [ "$allow_pass" = 1 ] && [ "$actual" != "$ddr" ]; then hp_camera_write_value /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq "$ddr" || :; actual=$(hp_camera_first_int /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq 2>/dev/null); fi
  [ "$actual" = "$ddr" ] || fail="$fail ddr=$actual/$ddr"
  for pair in "/dev/cpuset/background/cpus $HP_CAMERA_BG" "/dev/cpuset/system-background/cpus $HP_CAMERA_SYS_BG" "/dev/cpuset/foreground/cpus $HP_CAMERA_FOREGROUND"; do
   set -- $pair; wanted=$2; [ -r "$1" ] || { fail="$fail ${1##*/}=missing"; continue; }; actual=$(head -n 1 "$1" 2>/dev/null)
   if [ "$allow_pass" = 1 ] && [ "$actual" != "$wanted" ]; then guard_value "$1" "$wanted" || :; actual=$(head -n 1 "$1" 2>/dev/null); fi
   [ "$actual" = "$wanted" ] || fail="$fail ${1##*/}=$actual/$wanted"
  done
  actual=$(head -n 1 /dev/cpuset/top-app/cpus 2>/dev/null)
  if [ "$allow_pass" = 1 ] && [ "$actual" != "$HP_CAMERA_TOP_APP" ]; then scene_top_tree "$HP_CAMERA_TOP_APP" || :; actual=$(head -n 1 /dev/cpuset/top-app/cpus 2>/dev/null); fi
  [ "$actual" = "$HP_CAMERA_TOP_APP" ] || fail="$fail top-app=$actual/$HP_CAMERA_TOP_APP"
  # EAS ioctl is write-only on this vendor interface; successful writes are tracked per entry.
  if [ "$(cat "$STATE/camera.eas-applied" 2>/dev/null)" != "$key" ]; then
   if [ "$allow_pass" = 1 ] && [ -x "$LIVE/bin/hp-eas" ]; then
    if "$LIVE/bin/hp-eas" camera >/dev/null 2>> "$STATE/camera-eas.log"; then echo "$key" > "$STATE/camera.eas-applied"; else fail="$fail eas=ioctl-failed"; fi
   else fail="$fail eas=not-applied"; fi
  fi
  if [ -z "$fail" ]; then
   if [ "$(cat "$STATE/camera.eas-applied" 2>/dev/null)" = "$key" ]; then
    # Keep the EAS limitation separate from actual hardware constraint errors.
    echo "eas=write-only-ioctl-ok" > "$STATE/camera.eas-note"
   fi
   rm -f "$STATE/camera.constrained" "$STATE/camera.guard-log.at"
   rm -f "$STATE/camera.repair-limit"; return 0
  fi
  if [ "$allow_pass" = 1 ] && [ "$pass" = 0 ]; then pass=1; sleep 0.1; continue; fi
  break
 done
 [ "$record" = 1 ] || return 1
 [ ! -r "$STATE/camera.constrained" ] || old_fail=$(head -n 1 "$STATE/camera.constrained" 2>/dev/null)
 if [ "$fail" != "$old_fail" ]; then
  printf '%s\n' "$fail" > "$STATE/camera.constrained"
  failure_changed=1
 fi
 [ "$pass" = 0 ] || echo "$key" > "$STATE/camera.repair-limit"
 now_ms=$(hp_now_ms)
 [ ! -r "$STATE/camera.guard-log.at" ] || read logged_at < "$STATE/camera.guard-log.at"
 case "$logged_at" in ''|*[!0-9]*) logged_at=0;; esac
 if [ "$failure_changed" = 1 ] || [ $((now_ms-logged_at)) -ge 30000 ]; then
  echo "$(date '+%F %T') camera guard constrained:$fail" >> "$STATE/camera-guard.log"
  hp_rotate_file "$STATE/camera-guard.log" 262144
  echo "$now_ms" > "$STATE/camera.guard-log.at"
 fi
 return 1
}
# Correct only after a read-only pass observes drift. If Scene already holds
# the camera target, the normal heartbeat performs no hardware writes at all.
hp_camera_guard_once() {
 local result
 if hp_camera_guard_impl 0 0; then
  echo camera > "$STATE/last-core-mode" 2>/dev/null || :
  return 0
 fi
 hp_camera_guard_impl 1; result=$?
 # CPU6/7 online state was changed inside the camera scope. Invalidate the
 # ordinary core-mode cache so leaving camera always performs a real sync.
 echo camera > "$STATE/last-core-mode" 2>/dev/null || :
 return "$result"
}
hp_camera_guard_readonly() { hp_camera_guard_impl 0; }
hp_apply_camera_boost() {
 local base pkg expiry entering=0
 expiry=; pkg=; [ -r "$STATE/camera.lease" ] && read expiry pkg < "$STATE/camera.lease"
 [ -n "$pkg" ] || pkg=$(cat "$STATE/camera.package" 2>/dev/null)
 base=$(cat "$STATE/camera.base-mode" 2>/dev/null); [ -n "$base" ] || base=$(hp_get_mode)
 [ -n "$pkg" ] || return 1
 mkdir -p "$STATE"; chmod 700 "$STATE" 2>/dev/null || :
 if [ "$(cat "$STATE/thread-mode" 2>/dev/null)" != camera:boost ]; then entering=1; fi
 if [ "$entering" = 1 ] && [ -e "$STATE/guard.active" ]; then
  guard_restore || :
  release_group_metadata || :
  rm -f "$STATE/guard.active" "$STATE/profile-effective"
 fi
 if [ "$entering" = 1 ]; then
  hp_threads_release >/dev/null 2>&1 || :
  echo camera > "$STATE/last-core-mode" 2>/dev/null || :
  # A new scope is allowed a fresh bounded (at most two-pass) correction budget.
  rm -f "$STATE/camera.repair-limit" "$STATE/camera.ordinary-since" "$STATE/camera.guard-log.at"
 fi
 printf '%s\n' "$base" > "$STATE/camera.base-mode"
 printf '%s\n' "$pkg" > "$STATE/camera.package"
 printf '%s\n' "$pkg" > "$STATE/camera.active"
 echo 'camera:boost' > "$STATE/thread-mode"
 echo 'camera:active' > "$STATE/frequency-state"
 echo 'camera:boost standalone-managed' > "$STATE/thread-status"
 echo 'camera:boost' > "$STATE/bootstrap-mode"
 rm -f "$STATE/bridge-active" "$STATE/guard.error" "$STATE/guard.node-error" 2>/dev/null || :
 local result=0; hp_camera_guard_impl 1 || result=1
 [ -f "$STATE/guard.active" ] || touch "$STATE/guard.active"
 return "$result"
}
app_powersave() {
 [ "$(hp_effective_mode)" = powersave:app ]
}
hp_guard_once() {
 local a b attempt
 # v2.4.2 F1: native decision chain owns the guard tick when BACKEND=native.
 # Once v242_should_handle is true the tick is NEVER handed back to the legacy
 # path — a busy lock/seq conflict is a handled retry, not a reason to double-run.
 if command -v v242_should_handle >/dev/null 2>&1 && v242_should_handle; then
  v242_guard_tick || :
  return 0
 fi
 # Scene writes frequency-state from its active/inactive preset.  A rapid
 # screen-off/on cycle or an interrupted preset can leave powersave:inactive
 # behind even though this is an awake apply_control pass for
 # powersave:app.  Never let that stale marker pin the guard to the lower
 # inactive ceilings.  Active guard calls only occur after guard_tick has
 # ruled out screen-off, so normalize the intent before applying minima.
 if [ "$(hp_effective_mode)" = powersave:app ] &&
    [ "$(cat "$STATE/frequency-state" 2>/dev/null)" = powersave:inactive ]; then
  echo powersave:active > "$STATE/frequency-state"
 fi
 attempt=0
 while :; do
  rsc_direct; a=$?
  apply_scene_minima; b=$?
  [ "$a" != 0 ] || [ "$b" != 0 ] || break
  attempt=$((attempt+1)); [ "$attempt" -lt 4 ] || break; sleep 0.5
 done
 if [ "$a" = 0 ] && [ "$b" = 0 ]; then
  [ -f "$STATE/profile-effective" ] || touch "$STATE/profile-effective"
  rm -f "$STATE/guard.error" "$STATE/guard.node-error"
  [ -f "$STATE/guard.active" ] || touch "$STATE/guard.active"
  return 0
 fi
 echo "$(date '+%F %T') read-back failed after $attempt attempts rsc=$a policy=$b $(cat "$STATE/guard.node-error" 2>/dev/null)" > "$STATE/guard.error"
 return 1
}
# Standalone policy for global/per-package (old Scene XML) and camera lease.
hp_apply_standalone() {
 local mode min0 min1 min2 max0 max1 max2 gpu=6 ddr cpu idx lo hi node fg_cpus top_cpus pkg comp scope camera=0
 # v2.4.2 F1: any legacy direct-apply call routes through the native decision
 # chain when BACKEND=native (single writer; no dual bookkeeping).
 if command -v v242_should_handle >/dev/null 2>&1 && v242_should_handle; then v242_guard_tick || :; return 0; fi
 if hp_screen_off; then hp_apply_inactive; return 0; fi
 hp_foreground_refresh 0 || :
 pkg=$HP_FG_PACKAGE; comp=$HP_FG_COMPONENT
 if hp_camera_lease_active; then pkg=$(hp_camera_lease_value | awk '{print $2}'); fi
 if hp_effective_scope_wants_camera; then
  camera=1
  if [ "$(cat "$STATE/thread-mode" 2>/dev/null)" = camera:boost ] && [ ! -e "$STATE/camera.enter" ]; then
   rm -f "$STATE/camera.enter"; hp_camera_guard_once; return $?
  fi
  hp_apply_camera_boost; return $?
 fi
 # Stale camera from a Scene fallback is normalized to the resolved base scope.
 [ "$(hp_effective_mode)" != powercfg:never ] || :
 if [ -r "$SCENE/shared_prefs/powercfg.xml" ]; then mode=$(hp_resolve_mode_for_foreground "$pkg" "$comp"); else mode=$(hp_get_mode); fi
 case "$mode" in powersave|balance|performance|fast|pedestal) ;; *) mode=balance;; esac
 hp_sync_cores_for_mode "$mode" || :
 case "$mode" in
  powersave) min0=339000;max0=1400000;min1=622000;max1=1300000;min2=798000;max2=1400000;gpu=${HP_POWERSAVE_GPU:-36};ddr=754000000;;
  performance) min0=700000;max0=2100000;min1=800000;max1=2500000;min2=798000;max2=2700000;gpu=8;ddr=2067000000;;
  fast|pedestal) min0=700000;max0=2200000;min1=800000;max1=2800000;min2=798000;max2=3100000;gpu=6;ddr=2067000000;;
  *) mode=balance;min0=339000;max0=1800000;min1=622000;max1=2100000;min2=798000;max2=2100000;gpu=${HP_BALANCE_GPU:-24};ddr=754000000;;
 esac
 rsc_direct || :
 idx=0
 for cpu in 0 4 7; do
  eval "lo=\$min$idx; hi=\$max$idx"; node=/sys/devices/system/cpu/cpufreq/policy$cpu
  if [ "$cpu" = 7 ] && [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" = 0 ]; then idx=$((idx+1)); continue; fi
  [ ! -f "$node/scaling_min_freq" ] || guard_value "$node/scaling_min_freq" "$lo" minimum "$hi" || :
  [ ! -f "$node/scaling_max_freq" ] || guard_value "$node/scaling_max_freq" "$hi" || :
  idx=$((idx+1))
 done
 [ ! -f /sys/kernel/ged/hal/custom_upbound_gpu_freq ] || guard_value /sys/kernel/ged/hal/custom_upbound_gpu_freq "$gpu" || :
 [ ! -f /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq ] || guard_value /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq "$(hp_snap_ddr "$ddr" | awk '{print $1}')" || :
 case "$mode" in powersave) fg_cpus=0-5; top_cpus=0-5,7;; *) fg_cpus=0-7; top_cpus=0-7;; esac
 scene_top_tree "$top_cpus" || :
 for group in background system-background foreground; do
  case "$group" in background) wanted=$HP_BACKGROUND;; system-background) wanted=$HP_SYSTEM_BACKGROUND;; foreground) wanted=$fg_cpus;; esac
  guard_value "/dev/cpuset/$group/cpus" "$wanted" || :
 done
 hp_sync_state_file "$mode"
  echo "${mode}:app" > "$STATE/thread-mode"
 echo "${mode}:active" > "$STATE/frequency-state"
 echo "${mode}:app standalone-managed" > "$STATE/thread-status"
  rm -f "$STATE/guard.error" "$STATE/guard.node-error"
  rm -f "$STATE/camera.active" "$STATE/camera.lease" "$STATE/camera.eas-applied" "$STATE/camera.eas-note" "$STATE/camera.constrained" "$STATE/camera.repair-limit" "$STATE/camera.arbitrating"
 [ -f "$STATE/guard.active" ] || touch "$STATE/guard.active"
 return 0
}

# ---------- WebUI writes: one lock, XML truth, hash/generation aware ----------
hp_config_lock_acquire() {
 local n=0 owner stale gate="$STATE/config.lock.gate" gate_owner now mtime age
 # The gate serializes stale-owner reclamation and fresh acquisition.  A
 # contender that observed an old dead owner can never rename a lock created
 # by a racing winner, because only the gate holder touches config.lock.
 while [ "$n" -lt 60 ]; do
  n=$((n+1))
  if mkdir "$gate" 2>/dev/null; then
   echo $$ > "$gate/pid" 2>/dev/null || :
   owner=$(cat "$STATE/config.lock/pid" 2>/dev/null | head -n 1 | tr -cd '0-9')
   if [ -n "$owner" ] && kill -0 "$owner" 2>/dev/null; then
    rm -f "$gate/pid" 2>/dev/null || :; rmdir "$gate" 2>/dev/null || :
   else
    if [ -e "$STATE/config.lock" ]; then
     stale="$STATE/config.lock.stale.$$.$n"
     mv "$STATE/config.lock" "$stale" 2>/dev/null && rm -rf "$stale" 2>/dev/null || :
    fi
    if mkdir "$STATE/config.lock" 2>/dev/null; then
     echo $$ > "$STATE/config.lock/pid" 2>/dev/null || :
     chmod 700 "$STATE/config.lock" 2>/dev/null || :
     rm -f "$gate/pid" 2>/dev/null || :; rmdir "$gate" 2>/dev/null || :
     return 0
    fi
    rm -f "$gate/pid" 2>/dev/null || :; rmdir "$gate" 2>/dev/null || :
   fi
  else
   # Recover a gate left by a killed writer.  Missing-owner gates get a short
   # creation grace period so a contender never steals one during mkdir/write.
   gate_owner=$(cat "$gate/pid" 2>/dev/null | head -n 1 | tr -cd '0-9')
   if [ -n "$gate_owner" ] && ! kill -0 "$gate_owner" 2>/dev/null; then
    stale="$STATE/config.lock.gate.stale.$$.$n"
    mv "$gate" "$stale" 2>/dev/null && rm -rf "$stale" 2>/dev/null || :
   elif [ -z "$gate_owner" ]; then
    now=$(date +%s 2>/dev/null || echo 0); mtime=$(stat -c %Y "$gate" 2>/dev/null || echo 0)
    case "$now:$mtime" in *[!0-9:]*) now=0; mtime=0 ;; esac
    age=$((now - mtime))
    if [ "$now" -gt 0 ] && [ "$age" -ge 2 ]; then
     stale="$STATE/config.lock.gate.stale.$$.$n"
     mv "$gate" "$stale" 2>/dev/null && rm -rf "$stale" 2>/dev/null || :
    fi
   fi
  fi
  sleep 0.05 2>/dev/null || sleep 1
 done
 return 1
}
hp_config_lock_release() {
 rm -f "$STATE/config.lock/pid" 2>/dev/null || :; rmdir "$STATE/config.lock" 2>/dev/null || :
 rm -f "$STATE/config.lock.gate/pid" 2>/dev/null || :; rmdir "$STATE/config.lock.gate" 2>/dev/null || :
}
hp_config_bump_epoch() {
 local old=0; [ ! -r "$STATE/config.epoch" ] || old=$(cat "$STATE/config.epoch" 2>/dev/null)
 case "$old" in ''|*[!0-9]*) old=0;; esac
 echo $((old+1)) > "$STATE/config.epoch"; echo "$HP_BOOT_ID" > "$STATE/config.boot-id"
}
hp_camera_is_active_now() {
 hp_camera_lease_active || [ "$(hp_effective_mode)" = camera:boost ]
}
hp_set_mode() {
 local mode=$1 was_camera=0 result=0
 case "$mode" in powersave|balance|performance|fast|pedestal) ;; *) return 1;; esac
 hp_config_lock_acquire || return 3
 if hp_camera_is_active_now; then was_camera=1; fi
 if [ -d "$SCENE/shared_prefs" ]; then
  scene_stop >/dev/null 2>&1 || result=1
  if [ "$result" != 0 ]; then
   :
  elif [ -f "$SCENE/shared_prefs/powercfg.xml" ]; then
   hp_pref_checked "$SCENE/shared_prefs/powercfg.xml" string '*' "$mode" || result=1
  else
   pref "$SCENE/shared_prefs/powercfg.xml" string '*' "$mode" || result=1
  fi
 fi
 [ "$result" = 0 ] || { hp_config_lock_release; return 1; }
 hp_sync_state_file "$mode"
 hp_config_bump_epoch
 if [ "$was_camera" = 1 ]; then
  # Base change only: never run hp_sync_cores_for_mode or apply base minima here.
  echo "$mode" > "$STATE/camera.base-mode"
  echo "$(hp_now_ms)" > "$STATE/camera.rebase.at"
  [ ! -e "$STATE/guard.running" ] || [ ! -d "$SCENE/files" ] || true
 fi
 if [ -f "$SCENE/shared_prefs/global.xml" ] && { scene_enabled || native_alive; }; then scene_start_silent >/dev/null 2>&1 || true; fi
 # Standalone applies camera branch when lease is active, otherwise normal transition.
 hp_apply_standalone || result=1
 touch "$STATE/reapply.request"
 hp_config_lock_release
 return "$result"
}
hp_set_app_mode() {
 local pkg=$1 mode=$2 xml result=0
 case "$pkg" in ''|*[!A-Za-z0-9_.]*|.*|*.|*..*) return 1;; esac
 case "$pkg" in *.*) ;; *) return 1;; esac
 case "$mode" in powersave|balance|performance|fast|pedestal) ;; *) return 1;; esac
 xml="$SCENE/shared_prefs/powercfg.xml"
 # DB unavailable: never report a write that Scene cannot consume.
 [ -f "$SCENE/shared_prefs/global.xml" ] && [ -d "$SCENE/shared_prefs" ] || return 2
 [ -f "$xml" ] || return 2
 hp_config_lock_acquire || return 3
 cp -f "$xml" "$STATE/powercfg.last-good.xml" 2>/dev/null && chmod 600 "$STATE/powercfg.last-good.xml" 2>/dev/null || :
 scene_stop >/dev/null 2>&1 || result=1
 if [ "$result" = 0 ]; then hp_pref_checked "$xml" string "$pkg" "$mode" || result=1; fi
 if [ "$result" = 0 ]; then
  hp_config_bump_epoch
  echo "$pkg" > "$STATE/config.last-pkg"; echo "$mode" > "$STATE/config.last-mode"
  echo "$(sha256sum "$xml" | awk '{print $1}')" > "$STATE/config.target-hash"
 fi
 if [ -f "$SCENE/shared_prefs/global.xml" ]; then scene_start_silent >/dev/null 2>&1 || result=1; fi
 if [ "$result" = 0 ]; then echo "$(hp_now_ms)" > "$STATE/config.write-at"; touch "$STATE/config.pending"; fi
 hp_config_lock_release
 [ "$result" = 0 ] || return 1
 # Foreground package gets bloom seed immediately only after confirmed XML write.
 hp_apply_standalone || :
 return 0
}
hp_clear_app_mode() {
 local pkg=$1 xml result=0
 case "$pkg" in ''|*[!A-Za-z0-9_.]*|.*|*.|*..*) return 1;; esac
 case "$pkg" in *.*) ;; *) return 1;; esac
 xml="$SCENE/shared_prefs/powercfg.xml"
 [ -f "$SCENE/shared_prefs/global.xml" ] && [ -d "$SCENE/shared_prefs" ] || return 2
 [ -f "$xml" ] || return 2
 hp_config_lock_acquire || return 3
 cp -f "$xml" "$STATE/powercfg.last-good.xml" 2>/dev/null && chmod 600 "$STATE/powercfg.last-good.xml" 2>/dev/null || :
 scene_stop >/dev/null 2>&1 || result=1
 if [ "$result" = 0 ]; then hp_pref_checked "$xml" delete "$pkg" '' || result=1; fi
 if [ "$result" = 0 ]; then
  hp_config_bump_epoch
  echo "$pkg" > "$STATE/config.last-pkg"; echo clear > "$STATE/config.last-mode"
  echo "$(sha256sum "$xml" | awk '{print $1}')" > "$STATE/config.target-hash"
 fi
 if [ -f "$SCENE/shared_prefs/global.xml" ]; then scene_start_silent >/dev/null 2>&1 || result=1; fi
 if [ "$result" = 0 ]; then echo "$(hp_now_ms)" > "$STATE/config.write-at"; touch "$STATE/config.pending"; fi
 hp_config_lock_release
 [ "$result" = 0 ] || return 1
 hp_apply_standalone || :
 return 0
}

# ---------- Scene controller application ----------
apply_control() {
 local protected result original_top signature cached thread_status xml_mode eff_base scope on_lease want_camera=0
 [ ! -e "$STATE/stopping" ] || return 0
 if ! scene_enabled || ! native_alive; then hp_apply_standalone; return 0; fi
 xml_mode=$(hp_get_mode)
 hp_camera_lease_tick >/dev/null 2>&1 || :
 hp_effective_scope_wants_camera && want_camera=1
 scope=$(hp_effective_mode)
 # Camera must be the first routing decision. Never sync powersave cores or minima here.
 if [ "$scope" = camera:boost ]; then
  if [ "$want_camera" = 0 ]; then
   # Scene has not left the stale camera scope yet; arbitrate with resolved base.
   hp_apply_standalone
   return $?
  fi
  if [ -e "$STATE/guard.active" ]; then
   guard_restore || :
   release_group_metadata || :
   rm -f "$STATE/guard.active" "$STATE/profile-effective" "$STATE/ps.fast.signature"
  fi
  hp_threads_release >/dev/null 2>&1 || :
  if [ -z "$(cat "$STATE/camera.package" 2>/dev/null)" ]; then
   local _lpkg; _lpkg=$(cat "$STATE/camera.lease" 2>/dev/null | awk '{print $2}'); [ -z "$_lpkg" ] || echo "$_lpkg" > "$STATE/camera.package"
  fi
  [ -s "$STATE/camera.base-mode" ] || echo "$(hp_get_mode)" > "$STATE/camera.base-mode"
  hp_camera_guard_once; result=$?
  echo "camera:boost" > "$STATE/thread-mode"
  return "$result"
 fi
 if [ "$want_camera" = 1 ]; then
  # Scene is alive but failed to hold the expected camera scope: lease arbitration.
  echo scene-not-confirmed > "$STATE/camera.arbitrating"
  hp_apply_camera_boost; result=$?
  [ "$result" = 0 ] && log "CAMERA_ARBITRATION: Scene scope=$scope, lease retained camera:boost"
  return "$result"
 fi
 [ "$(cat "$STATE/thread-mode" 2>/dev/null)" = camera:boost ] && rm -f "$STATE/camera.active" "$STATE/camera.eas-applied" "$STATE/camera.repair-limit" "$STATE/camera.constrained"
 rm -f "$STATE/camera.arbitrating" "$STATE/ps.fast.signature" 2>/dev/null || :
 # Normal Scene scopes only. Unknown scopes resolve to XML global BEFORE any sync.
 if app_powersave; then
  hp_guard_once; result=$?; protected=1
  signature=$(stat -c '%y:%s' "$SCENE/shared_prefs/powercfg.xml") || signature=
  cached=; thread_status=; [ ! -r "$STATE/ps.fast.signature" ] || read cached < "$STATE/ps.fast.signature"
  [ ! -r "$STATE/thread-status" ] || read thread_status < "$STATE/thread-status"
  if [ -n "$signature" ] && [ "$signature" = "$cached" ] && [ ! -e "$STATE/bridge-active" ] && [ "$thread_status" = 'powersave:app scheduler-managed; affinity restore pending=false' ]; then
   return "$result"
  fi
 else protected=0; result=0; fi
 eff_base=${scope%%:*}
 case "$eff_base" in
  powersave|balance|performance|fast|pedestal)
   # current-mode mirrors Scene's global '*' only.  Per-app scopes (and
   # Scene's lockscreen standby scope) are reported through thread-mode and
   # must never rewrite the global mirror: doing so would make the WebUI
   # appear to change the global mode while an app override is foreground.
   if [ "$(cat "$STATE/current-mode" 2>/dev/null)" != "$xml_mode" ]; then hp_sync_state_file "$xml_mode"; fi
   hp_sync_cores_for_mode "$eff_base";;
  *)
   eff_base=$xml_mode
   if [ "$(cat "$STATE/current-mode" 2>/dev/null)" != "$xml_mode" ]; then hp_sync_state_file "$xml_mode"; fi
   hp_sync_cores_for_mode "$eff_base";;
 esac
 "$LIVE/bin/hp-affinity" prime "$STATE" "$LIVE" || {
  log 'Bootstrap query failed; existing native-scope guard already attempted'
  [ "$protected" = 1 ] && return "$result"
  return 1
 }
 if app_powersave; then
  hp_sync_state_file powersave; hp_sync_cores_for_mode powersave
  [ "$protected" = 1 ] || { hp_guard_once; result=$?; }
  if hp_threads_tick; then [ ! -e "$STATE/bridge-active" ] || :; else log 'Thread restore pending; hardware protection remains active'; fi
  return "$result"
 fi
 if [ -e "$STATE/guard.active" ]; then
  guard_restore || result=1
  if [ -r "$STATE/runtime/_dev_cpuset_top-app_cpus.value" ]; then
   read original_top < "$STATE/runtime/_dev_cpuset_top-app_cpus.value"
   scene_top_tree "$original_top" || result=1
  fi
  release_group_metadata || result=1
  [ "$result" != 0 ] || rm -f "$STATE/guard.active" "$STATE/profile-effective"
 fi
 hp_threads_tick || result=1
 return "$result"
}
release_live() {
 local result=0
 hp_camera_cancel_lease
 runtime_restore || result=1
 hp_threads_release || result=1
 guard_restore || result=1
 [ "$result" != 0 ] || rm -f "$STATE/guard.active"
 return "$result"
}
deploy() {
 local file tmp owner scene_ver
 ready || return 2
 stop_legacy
 if [ ! -f "$SCENE/shared_prefs/global.xml" ] && [ -d "$SCENE" ];then
  mkdir -p "$SCENE/shared_prefs"; owner=$(stat -c '%u:%g' "$SCENE")
  chown "$owner" "$SCENE/shared_prefs" && chmod 771 "$SCENE/shared_prefs"
  printf '<?xml version="1.0" encoding="utf-8"?>\n<map>\n</map>\n' > "$SCENE/shared_prefs/global.xml"
  chown "$owner" "$SCENE/shared_prefs/global.xml" && chmod 660 "$SCENE/shared_prefs/global.xml"
  restorecon "$SCENE/shared_prefs/global.xml" >/dev/null 2>&1 || :
 fi
 for file in 1 2 3 4 5;do [ -f "$SCENE/shared_prefs/global.xml" ] && break;sleep 1;done
 if [ ! -f "$SCENE/shared_prefs/global.xml" ]; then
  log 'Scene not initialized; starting in standalone mode (default balance)'
  snapshot_live || return 7
  rm -f /data/powercfg.json /data/powercfg.sh
  [ -f "$STATE/current-mode" ] || echo balance > "$STATE/current-mode"
  hp_initialize_cores || :
  hp_apply_standalone
  echo "$HP_BOOT_ID $HP_VERSION" > "$STATE/applied"
  return 0
 fi
 scene_stop || :
 pref "$SCENE/shared_prefs/global.xml" boolean dynamic_control false || return 6
 snapshot_live || return 7
 hp_thread_prepare || return 7
 owner=$(stat -c '%u:%g' "$SCENE")
 mkdir -p "$SCENE/files"
 rm -f "$SCENE/files/online_profile"* "$SCENE/shared_prefs/online_profile.xml" 2>/dev/null || :
 while IFS= read -r file;do
  case "$file" in ''|/*|*..*|*'//'*) return 8 ;; esac
  [ ! -L "$SCENE/files/$file" ] || return 8
  mkdir -p "$SCENE/files/$(dirname "$file")"
  [ "$(dirname "$file")" = . ] || { chown "$owner" "$SCENE/files/$(dirname "$file")";chmod 700 "$SCENE/files/$(dirname "$file")"; }
  tmp=$SCENE/files/$file.hp-new.$$
  [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || return 8
  cp "$LIVE/pack/$file" "$tmp" && cmp -s "$LIVE/pack/$file" "$tmp" && chown "$owner" "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$SCENE/files/$file" || return 8
  restorecon "$SCENE/files/$file" >/dev/null 2>&1 || :
 done < "$LIVE/managed-files.txt"
 rm -f /data/powercfg.json /data/powercfg.sh
 pref "$SCENE/shared_prefs/global.xml" string working_mode root &&
  pref "$SCENE/shared_prefs/global.xml" string scene_profile_source SOURCE_SCENE_ONLINE &&
  pref "$SCENE/shared_prefs/global.xml" boolean daemon_auto true &&
  pref "$SCENE/shared_prefs/global.xml" boolean dynamic_control true || return 9
 hp_sync_state_file "$(hp_get_mode)"
 pref "$SCENE/shared_prefs/powercfg.xml" string '*' "$(hp_get_mode)" || return 9
 scene_start_silent || return 11
 for file in $(seq 1 12);do pidof scene-daemon >/dev/null && break;sleep 1;done
 native_ready=0
 if pidof scene-daemon >/dev/null; then
  for file in $(seq 1 15); do
   if scene_enabled && native_alive && grep -q 'Scheduler \[Daemon\] - Start' "$SCENE/files/daemon.log" 2>/dev/null; then native_ready=1; break; fi
   if [ "$file" -ge 3 ] && ! hp_auto_enabled; then hp_repair_native || :; fi
   sleep 1
  done
 fi
 if [ "$native_ready" != 1 ]; then
  log 'Scene daemon unavailable; activating standalone hardware scheduler'
  [ -f "$STATE/current-mode" ] || echo balance > "$STATE/current-mode"
  hp_initialize_cores || :
  hp_camera_lease_tick >/dev/null 2>&1 || :
  hp_apply_standalone
  echo "$HP_BOOT_ID $HP_VERSION" > "$STATE/applied"
  return 0
 fi
 apply_control || log 'Initial mirror requires retry; details follow in guard.error'
 hp_initialize_cores || return 14
 scene_ver=$(dumpsys package com.omarea.vtools 2>/dev/null | awk '/versionCode=/{print $1;exit}')
 [ -z "$scene_ver" ] || echo "$scene_ver" > "$STATE/scene-version"
 echo "$(sha256sum "$LIVE/pack/manifest.json" | awk '{print $1}')" > "$STATE/pack-hash"
 echo "$HP_BOOT_ID $HP_VERSION" > "$STATE/applied"
 hp_config_bump_epoch
 log 'ENGINE_READY: native HP source, payload identity, root daemon and window monitor verified'
 for file in 0 4 7;do log "policy$file max=$(cat /sys/devices/system/cpu/cpufreq/policy$file/scaling_max_freq 2>/dev/null)";done
 return 0
}
restore_scene_backup() {
 local backup listing file member target parent
 backup=/data/adb/hp_scene_n1_backups/original-scene.tar.gz
 [ -s "$backup" ] || return 1
 listing=$STATE/restore-archive.list
 tar -tzf "$backup" > "$listing" || return 1
 while IFS= read -r file; do
  case "$file" in ''|/*|*..*|*'//'*) return 1 ;; esac
  member=data/user/0/com.omarea.vtools/files/$file
  if ! grep -qxF "$member" "$listing" && ! grep -qxF "./$member" "$listing"; then
   target=$SCENE/files/$file; parent=$(dirname "$target")
   [ ! -L "$parent" ] && [ ! -L "$target" ] || return 1
   [ ! -e "$target" ] || { [ -f "$target" ] && rm -f "$target"; } || return 1
  fi
 done < "$LIVE/managed-files.txt"
 tar -xzf "$backup" -C /
}
clean() {
 local file result
 ready || return 2
 touch "$STATE/stopping"
 stop_legacy
 scene_stop || return 3
 if [ -f "$SCENE/shared_prefs/global.xml" ];then
  pref "$SCENE/shared_prefs/global.xml" boolean dynamic_control false || return 4
  pref "$SCENE/shared_prefs/global.xml" boolean daemon_auto false || return 4
  pref "$SCENE/shared_prefs/global.xml" string scene_profile_source SOURCE_SCENE_ONLINE || return 4
 fi
 if [ -f "$SCENE/shared_prefs/powercfg.xml" ];then
  # Normalize unknown camera state and restore real base before older module takes over.
  local curbase; curbase=$(cat "$STATE/camera.base-mode" 2>/dev/null); [ -n "$curbase" ] || curbase=$(hp_get_mode)
  case "$curbase" in powersave|balance|performance|fast|pedestal) pref "$SCENE/shared_prefs/powercfg.xml" string '*' "$curbase" || return 4;; esac
  pref "$SCENE/shared_prefs/powercfg.xml" delete com.coolapk.market '' || return 4
 fi
 hp_cancel_recorder 2>/dev/null || :
 hp_cleanup_cores_prepare || return 6
 release_live || { log 'Release failed; state retained for retry';return 6; }
 hp_cleanup_cores_finish || return 6
 [ -s /data/adb/hp_scene_n1_backups/original-scene.tar.gz ] || { log 'Original backup missing; refusing destructive cleanup';return 6; }
 restore_scene_backup || return 6
 restorecon -R "$SCENE/files" "$SCENE/shared_prefs" >/dev/null 2>&1 || :
 if [ -e "$ACTIVE/remove" ] || [ -e "$STAGED/remove" ];then
  for module_dir in "$ACTIVE" "$STAGED";do
   [ -d "$module_dir" ] || continue
   [ ! -L "$module_dir" ] && [ ! -d "$module_dir/system" ] && [ ! -d "$module_dir/vendor" ] || return 8
   if [ -f "$module_dir/module.prop" ];then [ "$(sed -n 's/^id=//p' "$module_dir/module.prop")" = hp_scene_n1_ps ] || return 8
   else for entry in "$module_dir/"*;do [ -e "$entry" ] || continue; case "${entry##*/}" in remove|update|disable) ;;*) return 8;;esac; done; fi
  done
  rm -rf /data/adb/modules/hp_scene_n1_ps /data/adb/modules_update/hp_scene_n1_ps || return 8
 fi
 rm -rf /data/adb/hp_scene_n1 /data/adb/hp_scene_n1_recovery /data/adb/hp_scene_n1.lock /data/adb/hp_scene_n1.boot.lock || return 9
 rm -f /data/adb/hp_scene_n1_boot.log /data/powercfg.json /data/powercfg.sh /data/local/tmp/hp_scene_mode
 case "$LIVE" in /data/adb/hp_scene_n1_live) rm -rf "$LIVE" || return 7 ;;*) return 7 ;;esac
 rm -f /data/adb/hp_scene_n1_backups/original-scene.tar.gz /data/adb/hp_scene_n1_backups/original-scene.tar.gz.next || return 7
 rmdir /data/adb/hp_scene_n1_backups 2>/dev/null || :
 rm -f /data/local/tmp/hp_scene_n1-install.log "$LOG" /data/local/tmp/hp_scene_n1-v2204.log /data/local/tmp/hp_scene_n1-v2200.log /data/local/tmp/hp_scene_n1-v2201.log /data/local/tmp/hp_scene_n1-v2202.log /data/local/tmp/hp_scene_n1-v2203.log || return 7
}
hp_auto_enabled() { grep -q 'name="daemon_auto" value="true"' "$SCENE/shared_prefs/global.xml"; }
hp_repair_native() {
 local attempts
 scene_enabled || return 1
 attempts=$(cat "$STATE/native-repair-count" 2>/dev/null); case "$attempts" in ''|*[!0-9]*) attempts=0;;esac
 [ "$attempts" -lt 2 ] || { log 'Native auto-start repair limit reached';return 1; }
 echo $((attempts+1)) > "$STATE/native-repair-count" || return 1
 log 'NATIVE_RECOVERY: restoring required auto-start and restarting the stopped scheduler'
 scene_stop || return 1
 pref "$SCENE/shared_prefs/global.xml" boolean daemon_auto true || return 1
 echo pending > "$STATE/thread-mode" || return 1
 rm -f "$STATE/bootstrap-mode" "$STATE/bridge-active"
 scene_start_silent
}
