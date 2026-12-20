#!/system/bin/sh
# Read-only: no frequency, governor, affinity, group or service changes.
LIVE=/data/adb/hp_scene_n1_live
STATE=$LIVE/state
samples=${1:-15}
case "$samples" in ''|*[!0-9]*) echo 'Usage: diagnose-frequency.sh [1..60]';exit 2;;esac
[ "$samples" -ge 1 ] && [ "$samples" -le 60 ] || exit 2
read_value() {
  if [ -r "$1" ];then
    IFS= read -r diagnostic_value < "$1"
    printf '%s' "$diagnostic_value"
  else printf '%s' NA;fi
}
printf 'MODE=%s BOOTSTRAP=%s BRIDGE=%s FREQUENCY_STATE=%s\n' "$(read_value "$STATE/thread-mode")" "$(read_value "$STATE/bootstrap-mode")" "$(read_value "$STATE/bridge-active")" "$(read_value "$STATE/frequency-state")"
printf 'ONLINE=%s\n' "$(read_value /sys/devices/system/cpu/online)"
for group in top-app foreground background system-background;do
  printf 'GROUP=%s CPUS=%s UCLAMP_MIN=%s\n' "$group" "$(read_value /dev/cpuset/$group/cpus)" "$(read_value /dev/cpuctl/$group/cpu.uclamp.min)"
done
printf 'RSC_BREAK=%s\n' "$(read_value /sys/rsc/fas/fla_break_freq_enable)"
for stage in before after;do
  if [ "$stage" = after ];then
    count=0
    while [ "$count" -lt "$samples" ];do
      for cpu in 0 4;do
        policy=/sys/devices/system/cpu/cpufreq/policy$cpu
        printf 'SAMPLE=%s P=%s MIN=%s CUR=%s MAX=%s GOV=%s UP_US=%s DOWN_US=%s STATE=%s\n' "$count" "$cpu" "$(read_value "$policy/scaling_min_freq")" "$(read_value "$policy/scaling_cur_freq")" "$(read_value "$policy/scaling_max_freq")" "$(read_value "$policy/scaling_governor")" "$(read_value "$policy/sugov_ext/up_rate_limit_us")" "$(read_value "$policy/sugov_ext/down_rate_limit_us")" "$(read_value "$STATE/frequency-state")"
      done
      count=$((count+1))
      [ "$count" -ge "$samples" ] || sleep 1
    done
  fi
  printf 'RESIDENCY_%s\n' "$stage"
  for cpu in 0 4;do
    node=/sys/devices/system/cpu/cpufreq/policy$cpu/stats/time_in_state
    if [ -r "$node" ];then printf 'POLICY=%s\n' "$cpu";cat "$node";fi
  done
done
