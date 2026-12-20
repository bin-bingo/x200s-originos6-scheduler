#!/system/bin/sh
# X200s v2.4 read-only metrics for the restricted web API.
[ -n "${PATH##*/data/adb/ksu/bin*}" ] && PATH="/data/adb/ksu/bin:/data/adb/magisk:/data/adb/ap/bin:/system/bin:/system/xbin:/vendor/bin:$PATH"
export PATH
LIVE="${LIVE:-/data/adb/hp_scene_n1_live}"
[ -r "$LIVE/common.sh" ] || exit 1
. "$LIVE/common.sh"

WARNS=""
add_warn() { WARNS="$WARNS $1"; }

norm_int() {
  local v s=""
  case "$1" in
    -*) s="-"; v=${1#-} ;;
    +*) v=${1#+} ;;
    *) v=$1 ;;
  esac
  case "$v" in ''|*[!0-9]*) return 1 ;; esac
  v=${v#"${v%%[1-9]*}"}
  [ -n "$v" ] || v=0
  if [ "$s" = "-" ] && [ "$v" != 0 ]; then printf -- '-%s' "$v"; else printf '%s' "$v"; fi
  return 0
}

fmt_dec() {
  awk -v x="$1" 'BEGIN { s=sprintf("%.4f", x+0); sub(/0+$/, "", s); sub(/[.]$/, "", s); if (s=="" || s=="-") s="0"; print s }'
}

mah_from_uah() {
  awk -v x="$1" 'BEGIN { s=sprintf("%.3f", (x+0)/1000); sub(/0+$/, "", s); sub(/[.]$/, "", s); if (s=="") s="0"; print s }'
}

json_escape_stdin() {
  awk 'BEGIN { ORS="" }
  {
    gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, "\\r")
    if (NR > 1) printf "\\n"
    printf "%s", $0
  }'
}

json_string() {
  printf '"'
  printf '%s' "$1" | json_escape_stdin
  printf '"'
}

json_num() {
  local n
  if n=$(norm_int "$1" 2>/dev/null); then printf '%s' "$n"; else printf 'null'; fi
}

warning_array() {
  local w out="" seen=""
  for w in $WARNS; do
    case " $seen " in *" $w "*) continue ;; esac
    seen="$seen $w"
    [ -n "$out" ] && out="$out,"
    out="$out\"$w\""
  done
  printf '[%s]' "$out"
}

read_line() {
  [ -r "$1" ] || return 1
  head -n 1 "$1" 2>/dev/null | tr -d '\r\n'
}

read_number() {
  local raw
  [ -r "$1" ] || return 1
  raw=$(head -n 1 "$1" 2>/dev/null | tr -d '\r\n\t ')
  [ -n "$raw" ] || return 1
  norm_int "$raw" 2>/dev/null || return 1
}

# DDR 实际频点（Hz）。devfreq/mtk-dvfsrc-devfreq/cur_freq 只是 devfreq 的最低
# 请求档（本机恒 754000000），不是 DRAM 实际运行频率。Scene 的 DDR 监控读
# helio-dvfsrc 的 dvfsrc_dump 中 "DDR : 1534 Mbps" 一行，这里取同一来源并换算 Hz。
read_ddr_hz() {
  local f line
  for f in \
    /sys/kernel/helio-dvfsrc/dvfsrc_dump \
    /sys/devices/platform/10012000.dvfsrc/helio-dvfsrc/dvfsrc_dump \
    /sys/devices/platform/1c00f000.dvfsrc/1c00f000.dvfsrc:dvfsrc-helper/dvfsrc_dump \
    /sys/devices/platform/soc/1c00f000.dvfsrc/helio-dvfsrc/dvfsrc_dump; do
    [ -r "$f" ] || continue
    line=$(awk '/^[[:space:]]*DDR[[:space:]]*:/ { sub(/^[^:]*:[[:space:]]*/, ""); sub(/[[:space:]].*$/, ""); print; exit }' "$f" 2>/dev/null)
    case "$line" in ''|*[!0-9]*) continue ;; esac
    [ "$line" -gt 0 ] 2>/dev/null || continue
    # mksh 的算术是 32 位，3094*1000000 会溢出成负数；直接补 6 个 0 拼十进制。
    printf '%s000000' "$line"
    return 0
  done
  return 1
}

# Optional, machine-confirmed battery metadata.  No values are guessed.
# Supported: nominal_voltage_v, nominal_voltage_mv, charge_full_design_uah,
# charge_full_design_mah, charge_full_uah, charge_full_mah (camelCase aliases
# with underscores/hyphens are normalised).
load_battery_conf() {
  local k v
  CONF_NOMINAL=""
  CONF_NOMINAL_MV=""
  CONF_DESIGN=""
  CONF_FULL=""
  [ -r "$LIVE/bin/battery.conf" ] || return 0
  while IFS='=' read -r k v; do
    case "$k" in
      nominal_v) CONF_NOMINAL=$v ;;
      nominal_mv) CONF_NOMINAL_MV=$v ;;
      design_uah) CONF_DESIGN=$v ;;
      design_mah) CONF_DESIGN=$(awk -v x="$v" 'BEGIN { printf "%.0f", (x+0)*1000 }') ;;
      full_uah) CONF_FULL=$v ;;
      full_mah) CONF_FULL=$(awk -v x="$v" 'BEGIN { printf "%.0f", (x+0)*1000 }') ;;
    esac
  done <<EOF
$(awk '
  function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
  {
    line=$0; sub(/\r$/, "", line); line=trim(line)
    if (line=="" || line ~ /^#/) next
    i=index(line, "=")
    if (i>0) { k=trim(substr(line,1,i-1)); v=trim(substr(line,i+1)) }
    else {
      k=line; sub(/[ \t].*$/, "", k)
      v=line; sub(/^[^ \t]+[ \t]*/, "", v); v=trim(v)
    }
    k=tolower(k); gsub(/[_ -]/, "", k)
    if (v !~ /^[0-9]+([.][0-9]+)?$/) next
    if (k=="nominalvoltagev" || k=="nominalvoltage" || k=="nominalvolt") print "nominal_v=" v
    else if (k=="nominalvoltagemv" || k=="nominalvoltagemillivolt") print "nominal_mv=" v
    else if (k=="chargefulldesignuah" || k=="chargefulldesign") print "design_uah=" v
    else if (k=="chargefulldesignmah") print "design_mah=" v
    else if (k=="chargefulluah" || k=="chargefull") print "full_uah=" v
    else if (k=="chargefullmah") print "full_mah=" v
  }' "$LIVE/bin/battery.conf" 2>/dev/null)
EOF
}

battery_snapshot() {
  local raw n p
  B_STATUS=""; B_CAP=""; B_VOLT=""; B_CUR=""; B_CURRENT_RAW=""; B_POWER=""
  B_TEMP=""; B_SOC=""; B_CFD_SYS=""; B_CF_SYS=""; B_NOMINAL=""; B_CFD=""; B_CF=""
  B_STATUS_SOURCE=""; B_VOLTAGE_SOURCE=""; B_CURRENT_SOURCE=""; B_POWER_SOURCE=""
  B_STATUS_RAW=""
  raw=$(read_line /sys/class/power_supply/battery/status 2>/dev/null)
  raw=$(printf '%s' "$raw" | sed 's/^[ \t]*//; s/[ \t]*$//' | tr -cd 'A-Za-z0-9_ /.+-')
  if [ -n "$raw" ]; then B_STATUS=$raw; B_STATUS_RAW=$raw; else add_warn battery.status; fi

  raw=$(read_number /sys/class/power_supply/battery/capacity 2>/dev/null)
  if [ -n "$raw" ] && [ "$raw" -ge 0 ] 2>/dev/null && [ "$raw" -le 100 ] 2>/dev/null; then
    B_CAP=$raw
  else
    add_warn battery.capacity
  fi

  raw=$(read_number /sys/class/power_supply/battery/voltage_now 2>/dev/null)
  if [ -n "$raw" ] && [ "$raw" -ge 1000000 ] 2>/dev/null && [ "$raw" -le 20000000 ] 2>/dev/null; then
    B_VOLT=$raw
  else
    add_warn battery.voltage_now
  fi

  raw=$(read_number /sys/class/power_supply/battery/current_now 2>/dev/null)
  if [ -z "$raw" ]; then
    raw=$(read_number /sys/class/power_supply/battery/current_avg 2>/dev/null)
  fi
  if [ -n "$raw" ] && [ "${raw#-}" -le 20000000 ] 2>/dev/null; then
    B_CUR=$raw
    B_CURRENT_RAW=$raw
  else
    add_warn battery.current_now
  fi

  raw=$(read_number /sys/class/power_supply/battery/temp 2>/dev/null)
  if [ -n "$raw" ] && [ "${raw#-}" -le 2000 ] 2>/dev/null; then
    # Android battery temp is tenths of a degree C: 212 -> 21.2 C -> 21200 mC.
    B_TEMP=$(norm_int $(( ${raw#-} * 100 )) 2>/dev/null)
    if [ "$raw" -lt 0 ] 2>/dev/null; then B_TEMP=$((-B_TEMP)); fi
  else
    add_warn battery.temp
  fi

  # SoC junction thermal zone is already milli-degrees C.
  local z type t found=""
  for z in /sys/class/thermal/thermal_zone*; do
    [ -r "$z/type" ] || continue
    type=$(read_line "$z/type" 2>/dev/null)
    case "$type" in soc_max|soc_thermal|soc-thermal|soc|SoC*|SOC*) ;; *) continue ;; esac
    t=$(read_number "$z/temp" 2>/dev/null) || continue
    if [ -n "$t" ] && [ "${t#-}" -le 200000 ] 2>/dev/null; then B_SOC=$t; found=1; break; fi
  done
  if [ -z "$found" ]; then
    for z in /sys/class/thermal/thermal_zone*; do
      [ -r "$z/type" ] || continue
      type=$(read_line "$z/type" 2>/dev/null | tr 'A-Z' 'a-z')
      case "$type" in *soc*) ;; *) continue ;; esac
      t=$(read_number "$z/temp" 2>/dev/null) || continue
      if [ -n "$t" ] && [ "${t#-}" -le 200000 ] 2>/dev/null; then B_SOC=$t; break; fi
    done
  fi
  [ -n "$B_SOC" ] || add_warn thermal.soc_max

  raw=$(read_number /sys/class/power_supply/battery/charge_full_design 2>/dev/null)
  if [ -n "$raw" ] && [ "$raw" -gt 0 ] 2>/dev/null && [ "$raw" -le 100000000 ] 2>/dev/null; then B_CFD_SYS=$raw; fi
  raw=$(read_number /sys/class/power_supply/battery/charge_full 2>/dev/null)
  if [ -n "$raw" ] && [ "$raw" -gt 0 ] 2>/dev/null && [ "$raw" -le 100000000 ] 2>/dev/null; then B_CF_SYS=$raw; fi

  load_battery_conf
  # battery.conf nominal voltage: prefer explicit volts, else millivolts / 1000.
  if [ -n "$CONF_NOMINAL" ]; then
    n=$(awk -v x="$CONF_NOMINAL" 'BEGIN { if (x+0 >= 2.5 && x+0 <= 5.5) printf "%.4f", x+0 }' 2>/dev/null)
    [ -n "$n" ] && B_NOMINAL=$(fmt_dec "$n")
  fi
  if [ -z "$B_NOMINAL" ] && [ -n "$CONF_NOMINAL_MV" ]; then
    n=$(awk -v x="$CONF_NOMINAL_MV" 'BEGIN { if (x+0 >= 2500 && x+0 <= 5500) printf "%.4f", (x+0)/1000 }' 2>/dev/null)
    [ -n "$n" ] && B_NOMINAL=$(fmt_dec "$n")
  fi
  B_CFD=$B_CFD_SYS
  B_CF=$B_CF_SYS
  if [ -z "$B_CFD" ] && [ -n "$CONF_DESIGN" ] && [ "$CONF_DESIGN" -gt 0 ] 2>/dev/null && [ "$CONF_DESIGN" -le 100000000 ] 2>/dev/null; then B_CFD=$CONF_DESIGN; fi
  if [ -z "$B_CF" ] && [ -n "$CONF_FULL" ] && [ "$CONF_FULL" -gt 0 ] 2>/dev/null && [ "$CONF_FULL" -le 100000000 ] 2>/dev/null; then B_CF=$CONF_FULL; fi

  if [ -n "$B_VOLT" ] && [ -n "$B_CUR" ]; then
    local av=${B_VOLT#-} ac=${B_CUR#-}
    p=$(awk -v v="$av" -v i="$ac" -v s="$B_STATUS" -v cs="$B_CUR" 'BEGIN {
      p=int((v*i+500000000)/1000000000)
      if (s=="Charging") print p
      else if (s=="Discharging") print -p
      else if (s=="Full" || s=="Not charging") print 0
      else print ((cs<0) ? -p : p)
    }' 2>/dev/null)
    B_POWER=$(norm_int "$p" 2>/dev/null) || B_POWER=""
    if [ -z "$B_POWER" ]; then add_warn battery.power; fi
  else
    add_warn battery.power
  fi

  if [ -n "$B_CFD_SYS" ]; then B_CFD_SOURCE=sysfs; elif [ -n "$B_CFD" ]; then B_CFD_SOURCE=battery.conf; else B_CFD_SOURCE=""; fi
  if [ -n "$B_CF_SYS" ]; then B_CF_SOURCE=sysfs; elif [ -n "$B_CF" ]; then B_CF_SOURCE=battery.conf; else B_CF_SOURCE=""; fi
}

read_rsc_value() {
  local raw
  [ -r "$1" ] || return 1
  raw=$(head -n 1 "$1" 2>/dev/null | tr -d '\r\n' | tr -cd 'A-Za-z0-9_, .+:-')
  raw=$(printf '%s' "$raw" | sed 's/^[ \t]*//; s/[ \t]*$//')
  [ -n "$raw" ] || return 1
  printf '%s\n' "$raw"
}

# Read the shared foreground cache without forcing dumpsys while it is fresh.
# Controller/guard refreshes STATE/foreground.at in epoch milliseconds; a one
# second bound keeps the 2s dashboard poll light.  Missing/stale/clock-skewed
# timestamps fall back to common's bounded resolver.
read_foreground_cached() {
  local fg now ts f_ts
  fg=$(read_line "$STATE/foreground.package" 2>/dev/null | tr -cd 'A-Za-z0-9_.-')
  now=$(hp_now_ms 2>/dev/null | tr -cd '0-9')
  ts=$(read_line "$STATE/foreground.at" 2>/dev/null | tr -cd '0-9')
  if [ -n "$now" ] && [ -n "$ts" ]; then
    f_ts=$((now - ts))
    if [ "$f_ts" -ge 0 ] && [ "$f_ts" -lt 1000 ]; then
      printf '%s' "$fg"
      return 0
    fi
  fi
  hp_foreground_package 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_.-'
}

build_overview() {
  local phase engine scene_flag standalone_flag scene_ok=false global effective effective_base fg managed=1
  local camera_active=false whitelist_enabled=false recording=false
  local cpu_json="" i p online freq vmin vmax raw path f base online_flag
  local mem_line ram_total ram_avail swap_total swap_free
  local ddr gpu_idx gpu_freq rsc_break rsc_lock rsc_max cpuset_top cpuset_fg cpuset_sys cpuset_bg
  local constraints rec_json

  phase=$(read_line "$STATE/phase" 2>/dev/null | tr -cd 'A-Za-z0-9_.:-')
  [ -n "$phase" ] || phase=unknown
  [ "$(cat "$LIVE/config/managed.flag" 2>/dev/null | tr -cd '0-9' | head -c 1)" = 0 ] && managed=0

  if scene_enabled; then scene_flag=true; else scene_flag=false; fi
  if [ "$scene_flag" = true ] && native_alive; then scene_ok=true; fi
  if [ -e "$STATE/guard.active" ]; then standalone_flag=true; else standalone_flag=false; fi
  if [ "$scene_ok" = true ]; then
    engine=scene
  elif [ "$standalone_flag" = true ]; then
    engine=standalone
  else
    engine=unknown
  fi

  global=$(hp_get_mode 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_:.-')
  [ -n "$global" ] || global=unknown
  effective=$(hp_effective_mode 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_:.-')
  [ -n "$effective" ] || effective=$global
  effective_base=${effective%%:*}
  [ -n "$effective_base" ] || effective_base=unknown

  fg=$(read_foreground_cached)
  [ -n "$fg" ] || fg=$(read_line "$STATE/foreground.package" 2>/dev/null | tr -cd 'A-Za-z0-9_.-')

  if [ -e "$STATE/camera.active" ] || [ "$effective" = camera:boost ]; then camera_active=true; fi
  if hp_camera_whitelist_enabled; then whitelist_enabled=true; fi
  rec_json=$(/system/bin/sh "$LIVE/bin/power-recorder.sh" status 2>/dev/null)
  case "$rec_json" in *'"recording":true'*) recording=true ;; esac

  battery_snapshot

  i=0
  while [ "$i" -lt 8 ]; do
    case "$i" in
      0|1|2|3) p=0 ;;
      4|5|6) p=4 ;;
      *) p=7 ;;
    esac
    base="/sys/devices/system/cpu/cpu$i"
    online_flag=false
    raw=$(read_number "$base/online" 2>/dev/null)
    if [ "$raw" = 0 ]; then online_flag=false
    elif [ "$raw" = 1 ]; then online_flag=true
    else
      if [ "$i" -lt 6 ]; then online_flag=true; else online_flag=false; fi
      add_warn "cpu$i.online"
    fi

    freq=""
    for path in "$base/cpufreq/scaling_cur_freq" "$base/cpufreq/cpuinfo_cur_freq" \
      "/sys/devices/system/cpu/cpufreq/policy$p/scaling_cur_freq" \
      "/sys/devices/system/cpu/cpufreq/policy$p/cpuinfo_cur_freq"; do
      v=$(read_number "$path" 2>/dev/null) || continue
      [ "$v" -ge 0 ] 2>/dev/null && { freq=$v; break; }
    done
    [ -n "$freq" ] || add_warn "cpu$i.freq"

    vmin=""
    vmax=""
    for path in "/sys/devices/system/cpu/cpufreq/policy$p/scaling_min_freq" "$base/cpufreq/scaling_min_freq"; do
      v=$(read_number "$path" 2>/dev/null) || continue
      [ "$v" -ge 0 ] 2>/dev/null && { vmin=$v; break; }
    done
    for path in "/sys/devices/system/cpu/cpufreq/policy$p/scaling_max_freq" "$base/cpufreq/scaling_max_freq"; do
      v=$(read_number "$path" 2>/dev/null) || continue
      [ "$v" -ge 0 ] 2>/dev/null && { vmax=$v; break; }
    done
    [ -n "$vmin" ] || add_warn "cpu$i.min"
    [ -n "$vmax" ] || add_warn "cpu$i.max"
    [ -n "$cpu_json" ] && cpu_json="$cpu_json,"
    cpu_json="${cpu_json}{\"id\":$i,\"online\":$online_flag,\"policy\":$p,\"freq\":$(json_num "$freq"),\"min\":$(json_num "$vmin"),\"max\":$(json_num "$vmax")}"
    i=$((i + 1))
  done

  mem_line=$(awk 'BEGIN { t="-"; a="-"; st="-"; sf="-"; }
    /^MemTotal:/ { t=$2 } /^MemAvailable:/ { a=$2 }
    /^SwapTotal:/ { st=$2 } /^SwapFree:/ { sf=$2 }
    END { print t, a, st, sf }' /proc/meminfo 2>/dev/null)
  ram_total=""; ram_avail=""; swap_total=""; swap_free=""
  if [ -n "$mem_line" ]; then
    set -- $mem_line
    case "${1:-}" in ''|*[!0-9]*) add_warn meminfo.MemTotal ;; *) ram_total=$1 ;; esac
    case "${2:-}" in ''|*[!0-9]*) add_warn meminfo.MemAvailable ;; *) ram_avail=$2 ;; esac
    case "${3:-}" in ''|*[!0-9]*) add_warn meminfo.SwapTotal ;; *) swap_total=$3 ;; esac
    case "${4:-}" in ''|*[!0-9]*) add_warn meminfo.SwapFree ;; *) swap_free=$4 ;; esac
  else
    add_warn meminfo.MemTotal; add_warn meminfo.MemAvailable
    add_warn meminfo.SwapTotal; add_warn meminfo.SwapFree
  fi

  ddr=$(read_ddr_hz 2>/dev/null)
  [ -n "$ddr" ] && [ "$ddr" -ge 0 ] 2>/dev/null || { ddr=""; add_warn dvfsrc.ddr; }
  gpu_idx=$(read_number /sys/kernel/ged/hal/custom_upbound_gpu_freq 2>/dev/null)
  [ -n "$gpu_idx" ] && [ "$gpu_idx" -ge 0 ] 2>/dev/null || { gpu_idx=""; add_warn ged.custom_upbound_gpu_freq; }
  raw=$(read_line /sys/kernel/ged/hal/current_freqency 2>/dev/null)
  gpu_freq=$(printf '%s\n' "$raw" | awk '{ v=""; for (i=NF; i>=1; i--) if ($i ~ /^[0-9]+$/) { v=$i; break } print v }' 2>/dev/null)
  if [ -n "$gpu_freq" ] && gpu_freq=$(norm_int "$gpu_freq" 2>/dev/null) && [ "$gpu_freq" -ge 0 ] 2>/dev/null; then :; else gpu_freq=""; add_warn ged.current_freqency; fi

  rsc_break=$(read_rsc_value /sys/rsc/fas/fla_break_freq_enable 2>/dev/null) || { rsc_break=""; add_warn rsc.flaBreak; }
  rsc_lock=$(read_rsc_value /sys/rsc/fas/fla_freq_lock 2>/dev/null) || { rsc_lock=""; add_warn rsc.flaFreqLock; }
  rsc_max=$(read_rsc_value /sys/rsc/fas/freq_max 2>/dev/null) || { rsc_max=""; add_warn rsc.freqMax; }

  cpuset_top=$(read_line /dev/cpuset/top-app/cpus 2>/dev/null | tr -cd '0-9,-')
  [ -n "$cpuset_top" ] || { cpuset_top=""; add_warn cpusets.topApp; }
  cpuset_fg=$(read_line /dev/cpuset/foreground/cpus 2>/dev/null | tr -cd '0-9,-')
  [ -n "$cpuset_fg" ] || { cpuset_fg=""; add_warn cpusets.foreground; }
  cpuset_sys=$(read_line /dev/cpuset/system-background/cpus 2>/dev/null | tr -cd '0-9,-')
  [ -n "$cpuset_sys" ] || { cpuset_sys=""; add_warn cpusets.systemBackground; }
  cpuset_bg=$(read_line /dev/cpuset/background/cpus 2>/dev/null | tr -cd '0-9,-')
  [ -n "$cpuset_bg" ] || { cpuset_bg=""; add_warn cpusets.background; }

  constraints='[]'
  if [ -r "$STATE/guard.constraints" ]; then
    constraints=$(awk 'BEGIN { ORS=""; printf "[" }
      { sub(/\r$/, ""); if ($0 ~ /^[ \t]*$/) next
        line=$0; gsub(/\\/, "\\\\", line); gsub(/"/, "\\\"", line); gsub(/\t/, "\\t", line)
        if (n++) printf ","; printf "\"%s\"", line
      } END { printf "]" }' "$STATE/guard.constraints" 2>/dev/null)
  fi

  # Battery and capacity metadata.
  local b_status_json b_nom_json b_v_json b_i_json b_p_json b_cap_json b_temp_json b_soc_json
  [ -n "$B_STATUS" ] && b_status_json=$(json_string "$B_STATUS") || b_status_json=null
  [ -n "$B_NOMINAL" ] && b_nom_json=$B_NOMINAL || b_nom_json=null
  [ -n "$B_VOLT" ] && b_v_json=$B_VOLT || b_v_json=null
  [ -n "$B_CUR" ] && b_i_json=$B_CUR || b_i_json=null
  [ -n "$B_POWER" ] && b_p_json=$B_POWER || b_p_json=null
  [ -n "$B_CAP" ] && b_cap_json=$B_CAP || b_cap_json=null
  [ -n "$B_TEMP" ] && b_temp_json=$B_TEMP || b_temp_json=null
  [ -n "$B_SOC" ] && b_soc_json=$B_SOC || b_soc_json=null
  local cfd_json cf_json t_mah t_design t_full t_source
  [ -n "$B_CFD" ] && cfd_json=$B_CFD || cfd_json=null
  [ -n "$B_CF" ] && cf_json=$B_CF || cf_json=null
  if [ -n "$B_CFD" ]; then
    t_mah=$(mah_from_uah "$B_CFD"); t_design=$t_mah
    if [ "$B_CFD_SOURCE" = sysfs ]; then t_source='"sysfs"'; else t_source='"battery.conf"'; fi
  else
    t_mah=null; t_design=null; t_source=null
  fi
  if [ -n "$B_CF" ]; then t_full=$(mah_from_uah "$B_CF"); else t_full=null; fi

  # §17.5 effective full capacity / remaining-energy estimate.  charge_full is
  # trusted only when it is plausible against design (0.5x..1.5x); otherwise
  # fall back to design.  Without design, a healthy charge_full is marked rough.
  local eff_uah="" cap_source="" est_flag=""
  local eff_json=null cs_json=null est_json=null design_wh_json=null eff_wh_json=null rem_wh_json=null
  if [ -n "$B_CF" ] && [ -n "$B_CFD" ]; then
    if awk -v f="$B_CF" -v d="$B_CFD" 'BEGIN { exit !((f+0) >= (d+0)*0.5 && (f+0) <= (d+0)*1.5) }' 2>/dev/null; then
      eff_uah=$B_CF; cap_source=charge_full; est_flag=false
    else
      eff_uah=$B_CFD; cap_source=design; est_flag=true
    fi
  elif [ -n "$B_CFD" ]; then
    eff_uah=$B_CFD; cap_source=design; est_flag=true
  elif [ -n "$B_CF" ]; then
    eff_uah=$B_CF; cap_source=rough; est_flag=true
  fi
  if [ -n "$eff_uah" ]; then
    eff_json=$eff_uah
    cs_json=$(json_string "$cap_source")
    est_json=$est_flag
    if [ -n "$B_NOMINAL" ]; then
      eff_wh_json=$(awk -v u="$eff_uah" -v v="$B_NOMINAL" 'BEGIN { printf "%.4f", (u+0)/1000000*(v+0) }' 2>/dev/null)
    fi
  fi
  if [ -n "$B_CFD" ] && [ -n "$B_NOMINAL" ]; then
    design_wh_json=$(awk -v u="$B_CFD" -v v="$B_NOMINAL" 'BEGIN { printf "%.4f", (u+0)/1000000*(v+0) }' 2>/dev/null)
  fi
  if [ -n "$eff_wh_json" ] && [ -n "$B_CAP" ]; then
    rem_wh_json=$(awk -v w="$eff_wh_json" -v c="$B_CAP" 'BEGIN { printf "%.4f", (w+0)*(c+0)/100 }' 2>/dev/null)
  fi
  local battery_extra
  battery_extra="\"effectiveFullUah\":$eff_json,\"designWh\":$design_wh_json,\"effectiveWh\":$eff_wh_json,\"remainingWh\":$rem_wh_json,\"capacitySource\":$cs_json,\"estimated\":$est_json"

  local fg_json global_json effective_json effective_base_json
  local camera_active_json whitelist_json recording_json standalone_json scene_json
  fg_json=$(json_string "$fg")
  global_json=$(json_string "$global")
  effective_json=$(json_string "$effective")
  effective_base_json=$(json_string "$effective_base")
  [ "$standalone_flag" = true ] && standalone_json=true || standalone_json=false
  [ "$whitelist_enabled" = true ] && whitelist_json=true || whitelist_json=false
  [ "$camera_active" = true ] && camera_active_json=true || camera_active_json=false
  [ "$recording" = true ] && recording_json=true || recording_json=false

  OVERVIEW_JSON=$(printf '%s\n' "{\"ok\":true,\"version\":\"v2.4.2\",\"phase\":$(json_string "$phase"),\"engine\":\"$engine\",\"sceneEnabled\":$scene_flag,\"standalone\":$standalone_json,\"globalMode\":$global_json,\"effectiveMode\":$effective_json,\"effectiveBase\":$effective_base_json,\"foregroundPackage\":$fg_json,\"cameraBoost\":$camera_active_json,\"cameraActive\":$camera_active_json,\"powerMw\":$b_p_json,\"voltageUv\":$b_v_json,\"currentUa\":$b_i_json,\"batteryMilliC\":$b_temp_json,\"socMilliC\":$b_soc_json,\"capacity\":$b_cap_json,\"batteryStatus\":$b_status_json,\"nominalVoltageV\":$b_nom_json,\"chargeFullDesignUah\":$cfd_json,\"chargeFullUah\":$cf_json,$battery_extra,\"battery\":{\"status\":$b_status_json,\"nominalVoltageV\":$b_nom_json,\"chargeFullDesignUah\":$cfd_json,\"chargeFullUah\":$cf_json,$battery_extra},\"totals\":{\"mah\":$t_mah,\"designMah\":$t_design,\"fullMah\":$t_full,\"source\":$t_source,$battery_extra},\"cores\":[${cpu_json}],\"recording\":$recording_json,\"ramTotalKb\":$(json_num "$ram_total"),\"ramAvailKb\":$(json_num "$ram_avail"),\"swapTotalKb\":$(json_num "$swap_total"),\"swapFreeKb\":$(json_num "$swap_free"),\"ddrHz\":$(json_num "$ddr"),\"gpuIndex\":$(json_num "$gpu_idx"),\"gpuFreq\":$(json_num "$gpu_freq"),\"rsc\":{\"flaBreak\":$( [ -n "$rsc_break" ] && json_string "$rsc_break" || printf null),\"flaFreqLock\":$( [ -n "$rsc_lock" ] && json_string "$rsc_lock" || printf null),\"freqMax\":$( [ -n "$rsc_max" ] && json_string "$rsc_max" || printf null)},\"cpusets\":{\"topApp\":$( [ -n "$cpuset_top" ] && json_string "$cpuset_top" || printf null),\"foreground\":$( [ -n "$cpuset_fg" ] && json_string "$cpuset_fg" || printf null),\"systemBackground\":$( [ -n "$cpuset_sys" ] && json_string "$cpuset_sys" || printf null),\"background\":$( [ -n "$cpuset_bg" ] && json_string "$cpuset_bg" || printf null)},\"constraints\":$constraints,\"warnings\":$(warning_array),\"unavailable\":$(warning_array),\"cameraWhitelistEnabled\":$whitelist_json,\"managedFlag\":$managed}")
  case "$rec_json" in
    *'"ok":true'*) LAST_RECORDER_JSON=$rec_json ;;
    *) LAST_RECORDER_JSON=null ;;
  esac
}

read_mode_metadata() {
  local file="$LIVE/bin/mode-metadata.json" first
  [ -r "$file" ] && [ -s "$file" ] || return 1
  # Metadata has no top-level "ok"; the only validity gate here is that the
  # first non-whitespace byte starts a JSON object.
  first=$(tr -d '[:space:]' < "$file" 2>/dev/null | head -c 1)
  [ "$first" = "{" ] || return 1
  cat "$file"
}

case "${1:-overview}" in
  overview|power-live)
    build_overview
    printf '%s\n' "$OVERVIEW_JSON"
    ;;
  snapshot-fields)
    # One build_overview pass yields both the metrics and the full recorder
    # status collected during that same pass.
    build_overview
    printf '"metrics":%s,"recorder":%s\n' "$OVERVIEW_JSON" "$LAST_RECORDER_JSON"
    ;;
  modes)
    if read_mode_metadata; then exit 0; fi
    printf '%s\n' '{"ok":false,"error":"模式元数据不存在或不可读","code":"E_METADATA"}'
    exit 1
    ;;
  *) printf '%s\n' '{"ok":false,"error":"未知指标命令","code":"E_USAGE"}'; exit 2 ;;
esac
