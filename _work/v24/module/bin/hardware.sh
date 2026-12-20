guard_snapshot() {
  local node name
  runtime_epoch || return 1
  [ -f "$STATE/guard.ready" ] && return 0
  mkdir -p "$STATE/guard" || return 1
  : > "$STATE/guard/nodes" || return 1
  for node in "$CONTROL" /sys/rsc/fas/fla_freq_lock /sys/rsc/fas/freq_max; do
    [ -f "$node" ] || continue
    name=${node##*/}
    stat -c '%u:%g %a' "$node" > "$STATE/guard/$name.meta" || return 1
    if [ "$node" = "$CONTROL" ];then
      head -n 1 "$node" > "$STATE/guard/$name.value" || return 1
    fi
    echo "$node" >> "$STATE/guard/nodes" || return 1
  done
  touch "$STATE/guard.ready"
}

# CPUFreq minimum read-back is an aggregate of all frequency QoS requests.
# A successful minimum request can coexist with a higher vendor boost floor.
guard_readback_ok() {
  [ "$1" = "$2" ] && return 0
  [ "$3" = minimum ] || return 1
  case "$1:$2:$4" in *[!0-9:]*) return 1 ;; esac
  [ -n "$1" ] && [ -n "$2" ] && [ -n "$4" ] || return 1
  [ "$1" -ge "$2" ] && [ "$1" -le "$4" ]
}

# Compare before writes; require read-back. Never disable thermal protection.
guard_value() {
 local node wanted actual
 node=$1; wanted=$2
 # hp_snap_ddr carries a status word ("unavailable"/"constrained") for logs;
 # the devfreq sysfs node itself only accepts the numeric frequency.
 case "$node" in */mtk-dvfsrc-devfreq/min_freq) wanted=${wanted%% *};; esac
  [ -f "$node" ] || { echo "missing: $node" > "$STATE/guard.node-error"; return 1; }
  read actual < "$node" || { echo "read failed: $node" > "$STATE/guard.node-error"; return 1; }
  if [ "$actual" != "$wanted" ]; then
    chmod u+w "$node" && echo "$wanted" > "$node" || { echo "write failed: $node wanted=$wanted" > "$STATE/guard.node-error"; return 1; }
    read actual < "$node" || { echo "read-back failed: $node" > "$STATE/guard.node-error"; return 1; }
    guard_readback_ok "$actual" "$wanted" "${3:-exact}" "${4:-}" || { echo "mismatch: $node wanted=$wanted actual=$actual" > "$STATE/guard.node-error"; return 1; }
    if [ "$actual" != "$wanted" ]; then
      echo "$node requested=$wanted effective=$actual ceiling=$4" >> "$STATE/guard.constraints"
    fi
  fi
}
apply_scene_minima() {
  local state node cpu index lo hi ddr group wanted result
  [ -f "$STATE/runtime.ready" ] || return 1
  [ "$(hp_effective_mode)" = powersave:app ] || return 0
  state=active
  [ ! -r "$STATE/frequency-state" ] || read state < "$STATE/frequency-state"
  case "$state" in powersave:inactive) state=INACTIVE ;; *) state=ACTIVE ;; esac
  result=0; index=0
  rm -f "$STATE/guard.constraints"
  for cpu in 0 4 7; do
    eval 'lo=$HP_'"$state"'_MIN_'"$index"
    eval 'hi=$HP_'"$state"'_MAX_'"$index"
    node=/sys/devices/system/cpu/cpufreq/policy$cpu
    # An offline CPU7 policy cannot be read; never wake it for the guard.
    if [ "$cpu" = 7 ] && [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" = 0 ]; then
      index=$((index+1)); continue
    fi
    # All candidate maxima exceed every candidate minimum; transition is valid.
    guard_value "$node/scaling_min_freq" "$lo" minimum "$hi" || result=1
    guard_value "$node/scaling_max_freq" "$hi" || result=1
    index=$((index+1))
  done
  [ ! -f /sys/kernel/ged/hal/custom_upbound_gpu_freq ] || guard_value /sys/kernel/ged/hal/custom_upbound_gpu_freq "$HP_GPU_MAX_INDEX" || result=1
  eval 'ddr=$HP_'"$state"'_DDR'
  [ ! -f /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq ] || guard_value /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq "$(hp_snap_ddr "$ddr" | awk '{print $1}')" || :
  scene_top_tree "$HP_TOP_APP" || result=1
  for group in background system-background foreground; do
    case "$group" in background) wanted=$HP_BACKGROUND ;; system-background) wanted=$HP_SYSTEM_BACKGROUND ;; foreground) wanted=$HP_FOREGROUND ;; esac
    guard_value "/dev/cpuset/$group/cpus" "$wanted" || result=1
  done
  return "$result"
}

snapshot_node() {
  local node key
  node=$1
  case "$node" in /sys/devices/system/cpu/cpufreq/policy7/*)
    [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" != 0 ] || return 0 ;; esac
  [ -f "$node" ] && [ -r "$node" ] || return 0
  key=$(echo "$node" | tr / _)
  grep -qxF "$node" "$STATE/runtime/nodes" && return 0
  head -n 1 "$node" > "$STATE/runtime/$key.value" || return 1
  stat -c '%u:%g %a' "$node" > "$STATE/runtime/$key.meta" || return 1
  echo "$node" >> "$STATE/runtime/nodes"
}

restore_node() {
  local node key owner mode saved current result
  node=$1
  case "$node" in /sys/devices/system/cpu/cpufreq/policy7/*)
    [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" != 0 ] || return 0 ;; esac
  [ -f "$node" ] || return 0
  key=$(echo "$node" | tr / _)
  [ -f "$STATE/runtime/$key.value" ] && [ -s "$STATE/runtime/$key.meta" ] || return 1
  read owner mode < "$STATE/runtime/$key.meta"
  saved=$(head -n 1 "$STATE/runtime/$key.value")
  current=$(head -n 1 "$node")
  result=0
  # Some vendor core_ctl nodes reject stores while disabled, even if unchanged.
  # Always restore metadata; write a value only when it actually differs.
  if [ "$current" != "$saved" ]; then
    chmod u+w "$node" && cat "$STATE/runtime/$key.value" > "$node" || result=1
  fi
  chown "$owner" "$node" && chmod "$mode" "$node" || result=1
  return "$result"
}

runtime_restore() {
  local result p node key lo saved current
  same_runtime_boot || return 0
  [ -f "$STATE/runtime/nodes" ] || return 0
  result=0
  # Restore cluster capacity BEFORE waking newly available cores.  In
  # powersave, cpu4/core_ctl/max_cpus is 2 and cpu6 is offline; waking cpu6
  # first would fail until its saved capacity (max_cpus=3, enable=1) is back.
  # max/min are restored before enable so no transient impossible range is
  # installed.  These nodes are then also accepted by the generic restore
  # switch below (their second pass is a no-op).
  for cpu in 4 7; do
    for attr in max_cpus min_cpus enable; do
      node="/sys/devices/system/cpu/cpu$cpu/core_ctl/$attr"
      key=$(echo "$node" | tr / _)
      [ -f "$STATE/runtime/$key.value" ] || continue
      restore_node "$node" || result=1
    done
  done
  # Temporarily wake only CPUs that were captured as online, so their policy
  # nodes can be restored.  Final pass below returns every CPU to its saved
  # online value (including cpu6/7 which powersave or core switches changed).
  for node in /sys/devices/system/cpu/cpu[234567]/online; do
    key=$(echo "$node" | tr / _)
    saved=
    [ -r "$STATE/runtime/$key.value" ] && read saved < "$STATE/runtime/$key.value"
    [ "$saved" = 1 ] && { set_node "$node" 1 || result=1; }
  done
  for p in /sys/devices/system/cpu/cpufreq/policy*; do
    [ "$p" != /sys/devices/system/cpu/cpufreq/policy7 ] || [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" != 0 ] || continue
    node=$p/scaling_max_freq
    key=$(echo "$node" | tr / _)
    [ -r "$STATE/runtime/$key.value" ] || continue
    read lo < "$p/cpuinfo_min_freq"
    chmod u+w "$p/scaling_min_freq" "$node" && echo "$lo" > "$p/scaling_min_freq" && restore_node "$node" || result=1
  done
  # First widen parents to union(old,current); then restore children before parents.
  awk -F/ '/\/dev\/cpuset\// { print NF "|" $0 }' "$STATE/runtime/nodes" | sort -n > "$STATE/cpuset-order.txt" || return 1
  while IFS='|' read -r key node; do
    [ -f "$node" ] || continue
    key=$(echo "$node" | tr / _)
    read saved < "$STATE/runtime/$key.value"
    read current < "$node"
    [ -n "$saved" ] || continue
    chmod u+w "$node" && echo "${saved}${current:+,$current}" > "$node" || result=1
  done < "$STATE/cpuset-order.txt"
  sort -rn "$STATE/cpuset-order.txt" > "$STATE/cpuset-reverse.txt" || return 1
  while IFS='|' read -r key node; do restore_node "$node" || result=1; done < "$STATE/cpuset-reverse.txt"
  while IFS= read -r node; do
    case "$node" in
      /dev/cpuset/*/cpus|/sys/devices/system/cpu/cpu[234567]/online) continue ;;
      /sys/devices/system/cpu/cpufreq/policy*/sugov_ext/up_rate_limit_us|/sys/devices/system/cpu/cpufreq/policy*/sugov_ext/down_rate_limit_us|/sys/devices/system/cpu/cpufreq/policy*/scaling_min_freq|/sys/devices/system/cpu/cpufreq/policy*/scaling_max_freq|/sys/devices/system/cpu/cpu[2345]/online|/sys/devices/system/cpu/cpu[47]/core_ctl/enable|/sys/devices/system/cpu/cpu[47]/core_ctl/min_cpus|/sys/devices/system/cpu/cpu[47]/core_ctl/max_cpus|/sys/kernel/ged/hal/custom_upbound_gpu_freq|/sys/kernel/ged/hal/lowpwr_mode|/sys/kernel/ged/hal/custom_boost_gpu_freq|/sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq|/sys/class/devfreq/mtk-dvfsrc-devfreq/max_freq) ;;
      *) result=1; continue ;;
    esac
    restore_node "$node" || result=1
  done < "$STATE/runtime/nodes"
  for node in /sys/devices/system/cpu/cpu[234567]/online;do
    key=$(echo "$node" | tr / _)
    [ ! -r "$STATE/runtime/$key.value" ] || restore_node "$node" || result=1
  done
  # v2.4.2: a per-boot runtime snapshot can be a stale, already-tuned state
  # (for example left by v2.4.1 on the same boot).  On release never hand
  # back a narrowed window as "original": reset the scaling window to the
  # hardware envelope (cpuinfo_min_freq..cpuinfo_max_freq).
  for p in /sys/devices/system/cpu/cpufreq/policy*; do
    [ "$p" = /sys/devices/system/cpu/cpufreq/policy7 ] && [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" = 0 ] && continue
    [ -r "$p/cpuinfo_min_freq" ] && [ -r "$p/cpuinfo_max_freq" ] || continue
    read -r hwlo < "$p/cpuinfo_min_freq"
    read -r hwhi < "$p/cpuinfo_max_freq"
    chmod u+w "$p/scaling_max_freq" "$p/scaling_min_freq" 2>/dev/null || true
    echo "$hwhi" > "$p/scaling_max_freq" 2>/dev/null || result=1
    echo "$hwlo" > "$p/scaling_min_freq" 2>/dev/null || result=1
  done
  return "$result"
}

scene_top_tree() {
  local wanted actual cache tag node depth key
  wanted=$1
  case "$wanted" in ''|*[!0-9,-]*) return 1 ;; esac
  read actual < /dev/cpuset/top-app/cpus || return 1
  tag="$HP_BOOT_ID $HP_VERSION $wanted"
  cache=
  [ ! -r "$STATE/top-tree.cache" ] || read cache < "$STATE/top-tree.cache"
  [ "$actual" != "$wanted" ] || [ "$cache" != "$tag" ] || return 0
  find /dev/cpuset/top-app -type f -name cpus | awk -F/ '{print NF "|" $0}' | sort -n > "$STATE/top-tree.order" || return 1
  while IFS='|' read -r depth node; do snapshot_node "$node" || return 1; done < "$STATE/top-tree.order"
  # Work from the saved original masks, intersected with each target parent.
  awk -F'|' -v state="$STATE/runtime" -v wanted="$wanted" '
    function fill(s,a, n,i,j,k,b,e) {
      n=split(s,b,","); for(i=1;i<=n;i++){k=split(b[i],e,"-"); for(j=e[1];j<=(k==2?e[2]:e[1]);j++) a[j]=1}
    }
    function intersect(a,b, x,y,i,s) {
      fill(a,x); fill(b,y); s=""; for(i=0;i<8;i++) if(x[i]&&y[i]) s=s (s?",":"") i; return s
    }
    {node=$2; parent=node; sub(/\/[^\/]+\/cpus$/,"/cpus",parent);
     if(node=="/dev/cpuset/top-app/cpus") target[node]=wanted;
     else {key=node; gsub(/\//,"_",key); path=state "/" key ".value"; saved=""; getline saved < path; close(path);
       mask=intersect(saved,target[parent]); target[node]=(mask!=""?mask:target[parent]);}
     print $1 "|" node "|" target[node];
    }' "$STATE/top-tree.order" > "$STATE/top-tree.targets" || return 1
  while IFS='|' read -r depth node; do chmod u+w "$node" && echo 0-7 > "$node" || return 1; done < "$STATE/top-tree.order"
  sort -rn "$STATE/top-tree.targets" > "$STATE/top-tree.reverse" || return 1
  while IFS='|' read -r depth node key; do chmod u+w "$node" && echo "$key" > "$node" || return 1; done < "$STATE/top-tree.reverse"
  echo "$tag" > "$STATE/top-tree.cache"
}


exec_clean() {
  local toolbox
  for toolbox in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    [ -x "$toolbox" ] || continue
    exec "$toolbox" sh -c '
      for descriptor in /proc/self/fd/*; do
        descriptor=${descriptor##*/}
        case "$descriptor" in 0|1|2|*[!0-9]*) continue ;; esac
        eval "exec ${descriptor}>&-" || exit 125
      done
      exec "$@" </dev/null
    ' hp-clean "$@"
  done
  exec "$@" </dev/null
}

#!/system/bin/sh
# Same direct RSC writes as the working v2.15; no module-state dependency.
rsc_direct() {
  local node value result
  result=0
  node=/sys/rsc/fas/fla_break_freq_enable
  if [ -f "$node" ]; then
    read value < "$node"
    if [ "$value" != 0 ]; then
      chmod 644 "$node" && echo 0 > "$node" || result=1
    fi
    if [ ! -f "$STATE/rsc.metadata.ready" ] || [ "$value" != 0 ]; then
      chown 0:0 "$node" && chmod 444 "$node" || result=1
    fi
  fi
  for node in /sys/rsc/fas/fla_freq_lock /sys/rsc/fas/freq_max; do
    [ -f "$node" ] || continue
    [ -f "$STATE/rsc.metadata.ready" ] || { chown 0:0 "$node" && chmod 444 "$node"; } || result=1
  done
  [ "$result" != 0 ] || [ -f "$STATE/rsc.metadata.ready" ] || touch "$STATE/rsc.metadata.ready"
  return "$result"
}

guard_restore() {
  local node name owner mode current saved result
  same_runtime_boot || return 0
  [ -f "$STATE/guard/nodes" ] || return 0
  result=0
  while IFS= read -r node;do
    [ -f "$node" ] || continue
    name=${node##*/}
    [ -r "$STATE/guard/$name.meta" ] || { result=1;continue; }
    read owner mode < "$STATE/guard/$name.meta"
    if [ "$node" = "$CONTROL" ];then
      read saved < "$STATE/guard/$name.value"
      read current < "$node"
      [ "$saved" = "$current" ] || { chmod u+w "$node" && echo "$saved" > "$node"; } || result=1
    fi
    chown "$owner" "$node" && chmod "$mode" "$node" || result=1
  done < "$STATE/guard/nodes"
  rm -f "$STATE/rsc.metadata.ready"
  return "$result"
}

release_group_metadata() {
  local node key owner mode result
  same_runtime_boot || return 0
  result=0
  for node in /dev/cpuset/foreground/cpus /dev/cpuset/system-background/cpus /dev/cpuset/background/cpus;do
    key=$(echo "$node" | tr / _)
    [ ! -r "$STATE/runtime/$key.meta" ] || {
      read owner mode < "$STATE/runtime/$key.meta"
      chown "$owner" "$node" && chmod "$mode" "$node" || result=1
    }
  done
  return "$result"
}

isolate_controller() {
  local node result
  result=0
  for node in /sys/fs/cgroup/cgroup.procs /dev/memcg/cgroup.procs;do
    [ ! -w "$node" ] || { echo $$ > "$node"; } || result=1
  done
  # Use the ordinary system-background CPU group for this control loop.
  [ ! -w /dev/cpuset/system-background/tasks ] || echo $$ > /dev/cpuset/system-background/tasks || result=1
  echo -900 > /proc/$$/oom_score_adj || result=1
  cat /proc/$$/cgroup > "$STATE/supervisor.cgroup"
  if grep -Eq '^[0-9]+::/apps/|^[0-9]+:memory:/apps/' "$STATE/supervisor.cgroup";then result=1;fi
  if [ "$result" != 0 ];then log 'Controller isolation failed; refusing stale success state';return 1;fi
  log "SUPERVISOR pid=$$ isolated from app cgroups"
}

# One initialization per boot, or an explicit installation request. Never called
# from the guard tick; manual online/offline changes remain untouched afterward.
hp_initialize_cores() {
 local cpu node initialized target_val cur_mode
 initialized=$(cat "$STATE/cores.initialized.boot" 2>/dev/null)
 [ "$initialized" != "$HP_BOOT_ID" ] || [ -e "$STATE/cores.install.pending" ] || return 0
 cur_mode=$(hp_get_mode 2>/dev/null)
 for cpu in 6 7; do
  node=/sys/devices/system/cpu/cpu$cpu/online
  [ -f "$node" ] || { log "CPU$cpu online node missing"; return 1; }
  snapshot_node "$node" || return 1
 done
 if [ "$cur_mode" = powersave ]; then
  target_val="6=0,7=1"
  hp_set_single_core 6 0 || :
  hp_set_single_core 7 1 || :
  ( sleep 2; hp_set_single_core 6 0 >/dev/null 2>&1; hp_set_single_core 7 1 >/dev/null 2>&1 ) &
 else
  target_val="6=1,7=1"
  hp_set_single_core 6 1 || :
  hp_set_single_core 7 1 || :
 fi
 echo "${cur_mode:-balance}" > "$STATE/last-core-mode"
 echo "$HP_BOOT_ID" > "$STATE/cores.initialized.boot" || return 1
 rm -f "$STATE/cores.install.pending"
 log "CPU6/7 initialized to $target_val for mode=${cur_mode:-balance}; manual state is no longer controlled"
}

# Cleanup only: wake captured CPUs for frequency restoration, then restore the
# original online values/permissions after all requested limits are released.
hp_cleanup_cores_prepare() {
 local cpu node key lo hi
 for node in   /sys/devices/system/cpu/cpu4/core_ctl/enable   /sys/devices/system/cpu/cpu4/core_ctl/min_cpus   /sys/devices/system/cpu/cpu4/core_ctl/max_cpus   /sys/devices/system/cpu/cpu7/core_ctl/enable   /sys/devices/system/cpu/cpu7/core_ctl/min_cpus   /sys/devices/system/cpu/cpu7/core_ctl/max_cpus   /sys/devices/system/cpu/cpu6/online   /sys/devices/system/cpu/cpu7/online; do
  [ ! -f "$node" ] || chmod 644 "$node" 2>/dev/null || :
 done
 [ ! -f /sys/devices/system/cpu/cpu4/core_ctl/max_cpus ] || echo 3 > /sys/devices/system/cpu/cpu4/core_ctl/max_cpus 2>/dev/null || :
 [ ! -f /sys/devices/system/cpu/cpu7/core_ctl/max_cpus ] || echo 1 > /sys/devices/system/cpu/cpu7/core_ctl/max_cpus 2>/dev/null || :
 [ ! -f /sys/devices/system/cpu/cpu4/core_ctl/enable ] || echo 1 > /sys/devices/system/cpu/cpu4/core_ctl/enable 2>/dev/null || :
 [ ! -f /sys/devices/system/cpu/cpu7/core_ctl/enable ] || echo 1 > /sys/devices/system/cpu/cpu7/core_ctl/enable 2>/dev/null || :
 for cpu in 6 7; do
  node=/sys/devices/system/cpu/cpu$cpu/online
  key=$(echo "$node" | tr / _)
  [ ! -r "$STATE/runtime/$key.value" ] || set_node "$node" 1 || return 1
 done
 node=/sys/devices/system/cpu/cpufreq/policy7
 key=_sys_devices_system_cpu_cpufreq_policy7_scaling_max_freq
 if [ ! -r "$STATE/runtime/$key.value" ] && [ "$(cat /sys/devices/system/cpu/cpu7/online 2>/dev/null)" = 1 ]; then
  read lo < "$node/cpuinfo_min_freq" || return 1
  read hi < "$node/cpuinfo_max_freq" || return 1
  set_node "$node/scaling_min_freq" "$lo" && set_node "$node/scaling_max_freq" "$hi" || return 1
 fi
}
hp_cleanup_cores_finish() {
 local cpu node key
 for cpu in 6 7; do
  node=/sys/devices/system/cpu/cpu$cpu/online
  key=$(echo "$node" | tr / _)
  [ ! -r "$STATE/runtime/$key.value" ] || restore_node "$node" || return 1
 done
}
