#!/system/bin/sh
# X200s v2.4 power recorder.  Internal helper; webapi.sh is the only public entry.
[ -n "${PATH##*/data/adb/ksu/bin*}" ] && PATH="/data/adb/ksu/bin:/data/adb/magisk:/data/adb/ap/bin:/system/bin:/system/xbin:/vendor/bin:$PATH"
export PATH
LIVE="${LIVE:-/data/adb/hp_scene_n1_live}"
[ -r "$LIVE/common.sh" ] || exit 1
. "$LIVE/common.sh"

HP_POWER_CSV="${HP_POWER_CSV:-/data/local/tmp/hp_scene_power.csv}"
HEADER='epoch_ms,status,capacity,voltage_uv,current_ua,power_mw,battery_milli_c,soc_milli_c,ddr_hz,gpu_index,mode,foreground'
REQ="$STATE/power-recording.request"
PIDFILE="$STATE/power-recorder.pid"
ERRFILE="$STATE/power-recorder.error"
LOCK="$STATE/power-recorder.lock"
MAX_ROWS=7200
LOCKED=0

rec_is_uint() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  return 0
}

rec_req_get() {
  # key is supplied by this script only.
  [ -r "$REQ" ] || return 1
  awk -F= -v k="$1" '$1==k { v=substr($0, length(k)+2); gsub(/\r/, "", v); print v; exit }' "$REQ" 2>/dev/null
}

rec_csv_path() {
  local p
  p=$(rec_req_get csv 2>/dev/null)
  [ -n "$p" ] || p="$HP_POWER_CSV"
  printf '%s\n' "$p"
}

rec_write_request() {
  local tmp interval restarts csv
  interval=$1
  restarts=${2:-0}
  csv=${3:-$HP_POWER_CSV}
  tmp="$STATE/.power-recording.request.$$"
  umask 077
  printf 'boot_id=%s\ninterval=%s\nrestarts=%s\ncsv=%s\nstarted_ms=%s\n' \
    "$HP_BOOT_ID" "$interval" "$restarts" "$csv" "$(hp_now_ms)" > "$tmp" || return 1
  chmod 600 "$tmp" 2>/dev/null || :
  mv -f "$tmp" "$REQ" || { rm -f "$tmp"; return 1; }
}

rec_pid() {
  local p
  [ -r "$PIDFILE" ] || return 1
  p=$(cat "$PIDFILE" 2>/dev/null)
  rec_is_uint "$p" || return 1
  [ "$p" -gt 1 ] || return 1
  printf '%s\n' "$p"
}

rec_is_running() {
  local p
  p=$(rec_pid) || return 1
  kill -0 "$p" 2>/dev/null || return 1
  owned_pid "$p" "$LIVE/bin/power-recorder.sh" || return 1
}

rec_set_error() {
  umask 077
  printf '%s\n' "$1" > "$ERRFILE" 2>/dev/null || :
}

rec_lock_take() {
  local n=0 owner age now mtime
  while ! mkdir "$LOCK" 2>/dev/null; do
    owner=$(cat "$LOCK/owner" 2>/dev/null)
    rec_is_uint "$owner" || owner=""
    if [ -n "$owner" ] && owned_pid "$owner" "$LIVE/bin/power-recorder.sh" && kill -0 "$owner" 2>/dev/null; then
      n=$((n + 1))
      [ "$n" -lt 20 ] || return 1
      sleep 0.05 2>/dev/null || sleep 1
      continue
    fi
    if [ -z "$owner" ]; then
      # The owner is written immediately after mkdir; give it a moment.
      n=$((n + 1))
      if [ "$n" -lt 10 ]; then sleep 0.05 2>/dev/null || sleep 1; continue; fi
    fi
    now=$(date +%s 2>/dev/null || echo 0)
    mtime=$(stat -c %Y "$LOCK" 2>/dev/null || echo 0)
    rec_is_uint "$now" || now=0
    rec_is_uint "$mtime" || mtime=0
    age=$((now - mtime))
    # A named owner that is dead/not our script is stale immediately.
    # An ownerless directory is only stale after two seconds.
    if [ -n "$owner" ] || [ "$age" -gt 2 ]; then
      rm -rf "$LOCK"
    elif [ "$n" -ge 20 ]; then
      return 1
    else
      n=$((n + 1))
      sleep 0.05 2>/dev/null || sleep 1
    fi
  done
  umask 077
  printf '%s\n' "$$" > "$LOCK/owner" 2>/dev/null || { rmdir "$LOCK" 2>/dev/null; return 1; }
  LOCKED=1
  return 0
}

rec_lock_release() {
  local owner
  owner=$(cat "$LOCK/owner" 2>/dev/null)
  if [ "$owner" = "$$" ]; then
    rm -rf "$LOCK" 2>/dev/null || :
  fi
  LOCKED=0
}

rec_cleanup_loop() {
  local p
  p=$(cat "$PIDFILE" 2>/dev/null)
  [ "$p" = "$$" ] && rm -f "$PIDFILE" 2>/dev/null
  return 0
}

rec_kill_running() {
  local p n=0
  p=$(rec_pid) || { rm -f "$PIDFILE" 2>/dev/null; return 0; }
  if ! owned_pid "$p" "$LIVE/bin/power-recorder.sh"; then
    rm -f "$PIDFILE" 2>/dev/null
    return 0
  fi
  if kill -0 "$p" 2>/dev/null; then
    kill -TERM "$p" 2>/dev/null || :
    while [ "$n" -lt 30 ]; do
      kill -0 "$p" 2>/dev/null || break
      n=$((n + 1))
      sleep 0.1 2>/dev/null || sleep 1
    done
    if kill -0 "$p" 2>/dev/null && owned_pid "$p" "$LIVE/bin/power-recorder.sh"; then
      kill -KILL "$p" 2>/dev/null || :
      sleep 0.2 2>/dev/null || :
    fi
  fi
  rm -f "$PIDFILE" 2>/dev/null
  return 0
}

rec_ensure_csv() {
  local csv=$1 first tmp
  if [ -s "$csv" ]; then
    first=$(head -n 1 "$csv" 2>/dev/null)
    [ "$first" = "$HEADER" ] && { chmod 600 "$csv" 2>/dev/null || :; return 0; }
    # Never corrupt an incompatible file: move it aside, then start a fresh CSV.
    mv -f "$csv" "${csv}.legacy.$(date +%s 2>/dev/null || echo 0)" 2>/dev/null || return 1
  fi
  tmp="${csv}.init.$$"
  umask 077
  printf '%s\n' "$HEADER" > "$tmp" || { rm -f "$tmp"; return 1; }
  chmod 600 "$tmp" 2>/dev/null || :
  mv -f "$tmp" "$csv" || { rm -f "$tmp"; return 1; }
  chmod 600 "$csv" 2>/dev/null || :
  return 0
}

rec_spawn() {
  local interval=$1 restarts=$2 csv=$3 bb
  bb=$(hp_busybox)
  # Detach from the caller's process group/session.  Prefer BusyBox when it
  # provides setsid, then the PATH setsid/nohup used by Android and test shells.
  if [ -n "$bb" ] && "$bb" setsid true >/dev/null 2>&1; then
    ("$bb" setsid /system/bin/sh "$LIVE/bin/power-recorder.sh" _loop </dev/null >/dev/null 2>&1 &)
  elif command -v setsid >/dev/null 2>&1 && setsid true >/dev/null 2>&1; then
    (setsid /system/bin/sh "$LIVE/bin/power-recorder.sh" _loop </dev/null >/dev/null 2>&1 &)
  elif command -v nohup >/dev/null 2>&1; then
    (nohup /system/bin/sh "$LIVE/bin/power-recorder.sh" _loop </dev/null >/dev/null 2>&1 &)
  else
    (/system/bin/sh "$LIVE/bin/power-recorder.sh" _loop </dev/null >/dev/null 2>&1 &)
  fi
  sleep 0.1 2>/dev/null || sleep 1
  local n=0
  while [ "$n" -lt 20 ]; do
    if rec_is_running; then return 0; fi
    n=$((n + 1))
    sleep 0.1 2>/dev/null || sleep 1
  done
  return 1
}

rec_start_locked() {
  local interval=$1 running_interval restarts csv
  if rec_is_running; then
    running_interval=$(rec_req_get interval 2>/dev/null)
    if [ "$running_interval" = "$interval" ]; then
      rm -f "$ERRFILE" 2>/dev/null
      return 0
    fi
    rec_kill_running
  else
    rm -f "$PIDFILE" 2>/dev/null
  fi
  csv="$HP_POWER_CSV"
  rm -f "$ERRFILE" 2>/dev/null
  rec_write_request "$interval" 0 "$csv" || { rec_set_error E_REQUEST_WRITE; return 1; }
  if ! rec_spawn "$interval" 0 "$csv"; then
    rec_set_error E_START_FAILED
    return 1
  fi
  return 0
}

cmd_start() {
  local interval=$1 rc
  case "$interval" in 1|2|5) ;; *) echo E_INTERVAL; return 2 ;; esac
  rec_lock_take || { echo E_BUSY; return 3; }
  rec_start_locked "$interval"
  rc=$?
  rec_lock_release
  [ "$rc" = 0 ] || echo E_START_FAILED
  return "$rc"
}

cmd_stop() {
  rec_lock_take || return 3
  rec_kill_running
  rm -f "$REQ" "$PIDFILE" "$ERRFILE" 2>/dev/null
  rec_lock_release
  return 0
}

cmd_cancel() {
  local csv
  rec_lock_take || return 3
  rec_kill_running
  csv=$(rec_csv_path 2>/dev/null)
  # Only delete the configured recorder CSV and its own rotation temp names.
  [ -n "$csv" ] && rm -f "$csv" "$csv".init.* "$csv".rotate.* 2>/dev/null
  rm -f "$REQ" "$PIDFILE" "$ERRFILE" 2>/dev/null
  rec_lock_release
  return 0
}

cmd_reconcile() {
  local boot restarts rc csv interval now next pending delay
  [ -f "$REQ" ] || return 0
  boot=$(rec_req_get boot_id 2>/dev/null)
  if [ "$boot" != "$HP_BOOT_ID" ]; then
    # A soft reboot never restores an old request; keep the CSV for history.
    rec_lock_take || return 0
    if [ "$(rec_req_get boot_id 2>/dev/null)" != "$HP_BOOT_ID" ]; then
      rec_kill_running
      rm -f "$REQ" "$PIDFILE" "$ERRFILE" 2>/dev/null
    fi
    rec_lock_release
    return 0
  fi
  rec_is_running && return 0
  rec_lock_take || return 0
  [ -f "$REQ" ] || { rec_lock_release; return 0; }
  [ "$(rec_req_get boot_id 2>/dev/null)" = "$HP_BOOT_ID" ] || { rec_lock_release; return 0; }
  rec_is_running && { rec_lock_release; return 0; }
  interval=$(rec_req_get interval 2>/dev/null)
  case "$interval" in 1|2|5) ;; *) rec_set_error E_INTERVAL; rec_lock_release; return 1 ;; esac
  restarts=$(rec_req_get restarts 2>/dev/null)
  rec_is_uint "$restarts" || restarts=0
  now=$(hp_now_ms)
  next=$(rec_req_get next_retry_ms 2>/dev/null)
  rec_is_uint "$next" || next=0
  pending=$(rec_req_get retry_pending 2>/dev/null)
  if [ "$next" -gt "$now" ]; then rec_lock_release; return 0; fi
  csv=$(rec_csv_path 2>/dev/null)
  [ -n "$csv" ] || csv="$HP_POWER_CSV"
  rm -f "$PIDFILE" 2>/dev/null
  if [ "$restarts" = 0 ]; then
    # Initial launch is immediate.  The 2s instant is the first time a dead
    # child will be noticed as an unexpected exit, not a launch retry.
    restarts=1
    next=$((now + 2000))
    rec_write_request "$interval" "$restarts" "$csv" || { rec_set_error E_REQUEST_WRITE; rec_lock_release; return 1; }
    printf 'next_retry_ms=%s\nretry_pending=0\n' "$next" >> "$REQ" 2>/dev/null
    chmod 600 "$REQ" 2>/dev/null || :
    if rec_spawn "$interval" "$restarts" "$csv"; then rm -f "$ERRFILE" 2>/dev/null; rc=0
    else rec_set_error E_START_FAILED; rc=1; fi
    rec_lock_release
    return "$rc"
  fi
  if [ "$pending" = 1 ]; then
    # The backoff elapsed since the exit was detected.  This is the one path
    # allowed to launch an automatic retry.
    if rec_spawn "$interval" "$restarts" "$csv"; then
      rec_write_request "$interval" "$restarts" "$csv" || { rec_set_error E_REQUEST_WRITE; rec_lock_release; return 1; }
      printf 'next_retry_ms=%s\nretry_pending=0\n' "$next" >> "$REQ" 2>/dev/null
      chmod 600 "$REQ" 2>/dev/null || :
      rm -f "$ERRFILE" 2>/dev/null
      rc=0
    else
      rec_set_error E_RESTART_FAILED
      # A failed spawn is itself a failed attempt: count it and keep a finite
      # delay instead of hammering every controller tick.
      if [ "$restarts" -ge 4 ]; then rec_set_error E_RESTART_LIMIT
      else
        restarts=$((restarts + 1))
        case "$restarts" in 2) delay=4000 ;; 3) delay=8000 ;; *) delay=16000 ;; esac
        next=$((now + delay))
        rec_write_request "$interval" "$restarts" "$csv" || :
        printf 'next_retry_ms=%s\nretry_pending=1\n' "$next" >> "$REQ" 2>/dev/null
      fi
      rc=1
    fi
    rec_lock_release
    return "$rc"
  fi
  # The child exited before or after its grace deadline.  Schedule the next
  # retry relative to the moment the death is detected, never relative to an
  # old timestamp that may already have elapsed.
  if [ "$restarts" -ge 4 ]; then
    rec_set_error E_RESTART_LIMIT
    rec_lock_release
    return 1
  fi
  restarts=$((restarts + 1))
  case "$restarts" in 2) delay=4000 ;; 3) delay=8000 ;; *) delay=16000 ;; esac
  next=$((now + delay))
  rec_write_request "$interval" "$restarts" "$csv" || { rec_set_error E_REQUEST_WRITE; rec_lock_release; return 1; }
  printf 'next_retry_ms=%s\nretry_pending=1\n' "$next" >> "$REQ" 2>/dev/null
  chmod 600 "$REQ" 2>/dev/null || :
  rec_set_error E_PROCESS_EXITED
  rec_lock_release
  return 1
}

rec_json_str() {
  # Only backend-generated tokens pass through here; still escape JSON safely.
  printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g; s/\r/\\r/g' | tr -d '\n')"
}

cmd_status() {
  local running=false interval=0 count=0 err="" csv first total
  if rec_is_running; then
    running=true
    interval=$(rec_req_get interval 2>/dev/null)
    rec_is_uint "$interval" || interval=0
  fi
  csv=$(rec_csv_path 2>/dev/null)
  [ -n "$csv" ] || csv="$HP_POWER_CSV"
  if [ -r "$csv" ]; then
    first=$(head -n 1 "$csv" 2>/dev/null)
    total=$(wc -l < "$csv" 2>/dev/null | tr -d ' ')
    rec_is_uint "$total" || total=0
    if [ "$first" = "$HEADER" ]; then
      [ "$total" -gt 0 ] && count=$((total - 1)) || count=0
    else
      count=$total
    fi
  fi
  [ -r "$ERRFILE" ] && err=$(head -n 1 "$ERRFILE" 2>/dev/null | tr -cd 'A-Z0-9_')
  if [ -n "$err" ]; then
    printf '{"ok":true,"recording":%s,"interval":%s,"count":%s,"error":%s}\n' "$running" "$interval" "$count" "$(rec_json_str "$err")"
  else
    printf '{"ok":true,"recording":%s,"interval":%s,"count":%s,"error":null}\n' "$running" "$interval" "$count"
  fi
}

rec_mono_ms() {
  local up sec frac
  read up _ < /proc/uptime 2>/dev/null || { echo 0; return; }
  sec=${up%%.*}
  frac=${up#*.}
  frac="${frac}000"
  frac=${frac%"${frac#???}"}
  case "$sec$frac" in ''|*[!0-9]*) echo 0; return ;; esac
  echo $(( ${sec:-0} * 1000 + 1$frac - 1000 ))
}

rec_read_int() {
  # read first signed integer from a small sysfs file
  local f=$1 v
  [ -r "$f" ] || return 1
  v=$(head -n 1 "$f" 2>/dev/null | tr -d '\r\n\t ')
  [ -n "$v" ] || return 1
  case "$v" in -*) case "${v#-}" in ''|*[!0-9]*) return 1 ;; esac ;; *|+*) case "${v#+}" in ''|*[!0-9]*) return 1 ;; esac ;; esac
  printf '%s\n' "$v"
}

rec_read_ddr_hz() {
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
    printf '%s000000\n' "$line"
    return 0
  done
  return 1
}

rec_refresh_cache() {
  local v p
  REC_DDR=""
  REC_GPU=""
  REC_MODE=""
  REC_FG=""
  REC_DDR=$(rec_read_ddr_hz 2>/dev/null)
  v=$(rec_read_int /sys/kernel/ged/hal/custom_upbound_gpu_freq 2>/dev/null)
  [ -n "$v" ] && [ "$v" -ge 0 ] 2>/dev/null && REC_GPU=$v
  v=$(hp_effective_mode 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_:.-')
  [ -n "$v" ] || v=$(cat "$STATE/thread-mode" 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_:.-')
  REC_MODE=$v
  v=$(hp_foreground_package 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_.-')
  [ -n "$v" ] || v=$(cat "$STATE/foreground.package" 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_.-')
  REC_FG=$v
}

rec_soc_zone_temp() {
  local z type t
  for z in /sys/class/thermal/thermal_zone*; do
    [ -r "$z/type" ] || continue
    type=$(cat "$z/type" 2>/dev/null)
    case "$type" in soc_max|soc_thermal|soc-thermal|soc|SoC*|SOC*) ;; *) continue ;; esac
    t=$(rec_read_int "$z/temp" 2>/dev/null) || continue
    if [ -n "$t" ] && [ "${t#-}" -le 200000 ] 2>/dev/null; then printf '%s\n' "$t"; return 0; fi
  done
  return 1
}

rec_rotate_csv() {
  local csv=$1 total tmp
  [ -r "$csv" ] || return 0
  total=$(wc -l < "$csv" 2>/dev/null | tr -d ' ')
  rec_is_uint "$total" || return 0
  [ "$total" -gt $((MAX_ROWS + 1)) ] || return 0
  tmp="${csv}.rotate.$$"
  if { printf '%s\n' "$HEADER"; tail -n "$MAX_ROWS" "$csv"; } > "$tmp" 2>/dev/null; then
    chmod 600 "$tmp" 2>/dev/null || :
    mv -f "$tmp" "$csv" 2>/dev/null || rm -f "$tmp" 2>/dev/null
  else
    rm -f "$tmp" 2>/dev/null
  fi
}

rec_sample_once() {
  local csv=$1 epoch status btemp cap v cur power="" batt_mc="" soc_mc="" ddr gpu mode fg line vlen clen
  epoch=$(hp_now_ms)
  status=$(head -n 1 /sys/class/power_supply/battery/status 2>/dev/null | tr -d '\r\n' | tr ',' ';' | tr -cd 'A-Za-z0-9_; -')
  [ -n "$status" ] || status=unknown
  btemp=$(rec_read_int /sys/class/power_supply/battery/temp 2>/dev/null)
  if [ -n "$btemp" ] && [ "${btemp#-}" -le 2000 ] && [ "${btemp#-}" -ge 0 ] 2>/dev/null; then
    batt_mc=$((btemp * 100))
  fi
  soc_mc=$(rec_soc_zone_temp 2>/dev/null)
  [ -n "$soc_mc" ] || soc_mc=""
  cap=$(rec_read_int /sys/class/power_supply/battery/capacity 2>/dev/null)
  if [ -z "$cap" ] || [ "$cap" -lt 0 ] 2>/dev/null || [ "$cap" -gt 100 ] 2>/dev/null; then cap=""; fi
  v=$(rec_read_int /sys/class/power_supply/battery/voltage_now 2>/dev/null)
  if [ -n "$v" ] && { [ "$v" -lt 1000000 ] 2>/dev/null || [ "$v" -gt 20000000 ] 2>/dev/null; }; then v=""; fi
  cur=$(rec_read_int /sys/class/power_supply/battery/current_now 2>/dev/null)
  if [ -z "$cur" ]; then cur=$(rec_read_int /sys/class/power_supply/battery/current_avg 2>/dev/null); fi
  if [ -n "$cur" ] && [ "${cur#-}" -gt 20000000 ] 2>/dev/null; then cur=""; fi
  if [ -n "$v" ] && [ -n "$cur" ]; then
    vlen=${v#-}; clen=${cur#-}
    power=$(awk -v v="$vlen" -v i="$clen" -v s="$status" -v cs="$cur" 'BEGIN { av=v+0; ai=i+0; p=int((av*ai+500000000)/1000000000); if (s=="Charging") print p; else if (s=="Discharging") print -p; else if (s=="Full" || s=="Not charging") print 0; else print ((cs+0<0) ? -p : p) }' 2>/dev/null)
    case "$power" in
      -*) rec_is_uint "${power#-}" || power="" ;;
      *) rec_is_uint "$power" || power="" ;;
    esac
  fi
  ddr=$REC_DDR; gpu=$REC_GPU; mode=$REC_MODE; fg=$REC_FG
  line="$epoch,$status,$cap,$v,$cur,$power,$batt_mc,$soc_mc,$ddr,$gpu,$mode,$fg"
  if ! printf '%s\n' "$line" >> "$csv"; then
    rec_set_error E_CSV_WRITE
    return 1
  fi
  return 0
}

cmd_loop() {
  local csv interval boot step next now last_refresh iter=0 delta sleepsec sleepfrac total
  [ -f "$REQ" ] || exit 0
  [ "$(rec_req_get boot_id 2>/dev/null)" = "$HP_BOOT_ID" ] || exit 0
  interval=$(rec_req_get interval 2>/dev/null)
  case "$interval" in 1|2|5) ;; *) exit 1 ;; esac
  csv=$(rec_csv_path 2>/dev/null)
  [ -n "$csv" ] || csv="$HP_POWER_CSV"
  umask 077
  printf '%s\n' "$$" > "$PIDFILE" 2>/dev/null || exit 1
  chmod 600 "$PIDFILE" 2>/dev/null || :
  trap 'rec_cleanup_loop; exit 0' HUP INT TERM
  trap 'rec_cleanup_loop' EXIT
  rec_ensure_csv "$csv" || { rec_set_error E_CSV_INIT; exit 1; }
  step=$((interval * 1000))
  next=$(rec_mono_ms)
  last_refresh=$((next - 30000))
  while :; do
    [ -f "$REQ" ] || break
    boot=$(rec_req_get boot_id 2>/dev/null)
    [ "$boot" = "$HP_BOOT_ID" ] || break
    now=$(rec_mono_ms)
    if [ $((now - last_refresh)) -ge 30000 ]; then
      rec_refresh_cache
      last_refresh=$now
    fi
    rec_sample_once "$csv" || exit 1
    iter=$((iter + 1))
    if [ $((iter % 60)) -eq 0 ]; then
      rec_rotate_csv "$csv"
      # request disappears/replaced on stop; re-read interval safely
      [ -f "$REQ" ] || break
    fi
    next=$((next + step))
    now=$(rec_mono_ms)
    if [ "$now" -ge "$next" ]; then
      # Skip missed deadlines instead of back-filling a burst.
      delta=$((now - next))
      next=$((next + step * (delta / step + 1)))
    fi
    delta=$((next - now))
    if [ "$delta" -gt 0 ]; then
      sleepsec=$((delta / 1000))
      sleepfrac=$(printf '%03d' $((delta % 1000)) 2>/dev/null)
      sleep "$sleepsec.$sleepfrac" 2>/dev/null || sleep "$interval" 2>/dev/null || :
    fi
  done
  exit 0
}

case "${1:-}" in
  start) cmd_start "${2:-}" ;;
  stop) cmd_stop ;;
  cancel) cmd_cancel ;;
  reconcile) cmd_reconcile ;;
  status) cmd_status ;;
  _loop) cmd_loop ;;
  *) echo "usage: power-recorder.sh start 1|2|5 | stop | cancel | reconcile | status" >&2; exit 2 ;;
esac
exit $?
