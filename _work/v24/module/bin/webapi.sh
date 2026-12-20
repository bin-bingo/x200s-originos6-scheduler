#!/system/bin/sh
# X200s v2.4 restricted Web API.  This is the only permission-bearing entry:
# fixed commands, strict argv validation, fixed backend script paths, no eval,
# no arbitrary paths and no shell passthrough.
[ -n "${PATH##*/data/adb/ksu/bin*}" ] && PATH="/data/adb/ksu/bin:/data/adb/magisk:/data/adb/ap/bin:/system/bin:/system/xbin:/vendor/bin:$PATH"
export PATH
LIVE="${LIVE:-/data/adb/hp_scene_n1_live}"
[ -r "$LIVE/common.sh" ] || { printf '%s\n' '{"ok":false,"error":"common.sh 不可用","code":"E_BACKEND"}'; exit 1; }
. "$LIVE/common.sh"

LOCK="${STATE:-/data/adb/hp_scene_n1_live/state}/webapi.lock"
LOCK_HELD=0

# Called only while this process owns webapi.lock.  Publish the next revision
# atomically so read-only snapshots can detect a write crossing their capture.
bump_rev() {
  local cur next tmp
  cur=$(head -n 1 "$STATE/webapi.rev" 2>/dev/null | tr -d ' \t\r\n')
  case "$cur" in
    ''|*[!0-9]*) cur=0 ;;
  esac
  cur=${cur#"${cur%%[!0]*}"}
  [ -n "$cur" ] || cur=0
  next=$((cur + 1))
  tmp="$STATE/.webapi.rev.$$"
  ( umask 077; printf '%s\n' "$next" > "$tmp" ) 2>/dev/null || {
    rm -f "$tmp" 2>/dev/null
    return 1
  }
  mv -f "$tmp" "$STATE/webapi.rev" 2>/dev/null || {
    rm -f "$tmp" 2>/dev/null
    return 1
  }
  return 0
}

# POSIX shell JSON string.  Backslash, quote, tab, CR are escaped; newlines
# become \n; any other control byte is dropped so output is always valid JSON.
json_quote() {
  printf '"'
  printf '%s' "$1" | awk '
    BEGIN { ORS = "" }
    {
      s = $0
      gsub(/[[:cntrl:]]/, "", s)
      gsub(/\\/, "\\\\", s)
      gsub(/"/, "\\\"", s)
      if (NR > 1) printf "\\n"
      printf "%s", s
    }'
  printf '"'
}

fail() {
  local code=$1 msg=$2 rc=${3:-1}
  printf '{"ok":false,"error":%s,"code":%s}\n' "$(json_quote "$msg")" "$(json_quote "$code")"
  exit "$rc"
}

release_lock() {
  local owner
  if [ "$LOCK_HELD" = 1 ]; then
    owner=$(cat "$LOCK/owner" 2>/dev/null | head -n 1 | tr -cd '0-9')
    if [ "$owner" = "$$" ]; then rm -rf "$LOCK" 2>/dev/null; fi
    LOCK_HELD=0
  fi
}

lock_owner_live() {
  local owner=$1
  case "$owner" in ''|*[!0-9]*) return 1 ;; esac
  owned_pid "$owner" "$LIVE/bin/webapi.sh" 2>/dev/null || return 1
  kill -0 "$owner" 2>/dev/null || return 1
  return 0
}

acquire_write_lock() {
  local owner mtime now age tries=0
  while ! mkdir "$LOCK" 2>/dev/null; do
    if [ ! -d "$LOCK" ]; then
      fail E_LOCK "无法创建写锁"
    fi
    owner=$(cat "$LOCK/owner" 2>/dev/null | head -n 1 | tr -cd '0-9')
    mtime=$(stat -c %Y "$LOCK" 2>/dev/null)
    now=$(date +%s 2>/dev/null)
    age=0
    case "$mtime" in ''|*[!0-9]*) ;; *) case "$now" in ''|*[!0-9]*) ;; *) age=$((now - mtime)) ;; esac ;; esac
    # Age > 60s is stale even if the PID still looks alive (hung writer).
    if [ "$age" -gt 60 ] 2>/dev/null; then
      rm -rf "$LOCK.stale.$$" 2>/dev/null
      if mv "$LOCK" "$LOCK.stale.$$" 2>/dev/null; then
        rm -rf "$LOCK.stale.$$" 2>/dev/null
        tries=0
        continue
      fi
    fi
    if [ -n "$owner" ]; then
      if lock_owner_live "$owner"; then
        fail E_BUSY "已有写操作正在执行，请稍后重试" 3
      fi
      # Owner is dead, not owned by webapi.sh, or recycled: stale lock.
      rm -rf "$LOCK.stale.$$" 2>/dev/null
      if mv "$LOCK" "$LOCK.stale.$$" 2>/dev/null; then
        rm -rf "$LOCK.stale.$$" 2>/dev/null
        tries=0
        continue
      fi
    else
      # Owner file publication is immediate after mkdir; wait briefly if a
      # concurrent writer has just created it.  Unpublished locks become stale
      # by age above, otherwise report busy (never remove a fresh unknown lock).
      tries=$((tries + 1))
      if [ "$tries" -ge 10 ]; then
        fail E_BUSY "已有写操作正在执行，请稍后重试" 3
      fi
      sleep 0.1 2>/dev/null || sleep 1 2>/dev/null || :
    fi
  done
  if ! printf '%s\n' "$$" > "$LOCK/owner" 2>/dev/null; then
    rm -rf "$LOCK" 2>/dev/null
    fail E_LOCK "无法记录写锁所有者"
  fi
  LOCK_HELD=1
  trap 'release_lock' EXIT
  trap 'release_lock; exit 130' INT
  trap 'release_lock; exit 143' TERM
  trap 'release_lock; exit 129' HUP
  if ! bump_rev; then
    fail E_BACKEND "无法递增状态版本" 1
  fi
  return 0
}

is_mode() {
  case "$1" in powersave|balance|performance|fast) return 0 ;; *) return 1 ;; esac
}

is_pkg() {
  case "$1" in
    ''|*[!A-Za-z0-9_.]*|.*|*.|*..*) return 1 ;;
  esac
  case "$1" in *.*) return 0 ;; *) return 1 ;; esac
}

is_uint() {
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}

get_metrics_json() {
  local sub=$1 out rc
  out=$(/system/bin/sh "$LIVE/bin/metrics.sh" "$sub" 2>/dev/null)
  rc=$?
  if [ -n "$out" ]; then
    case "$out" in
      *'"ok":false'*)
        printf '%s\n' "$out"
        return 1
        ;;
    esac
    if [ "$rc" -eq 0 ]; then
      printf '%s\n' "$out"
      return 0
    fi
  fi
  fail E_BACKEND "指标后端不可用" 1
}

list_apps() {
  local bb out rc
  bb=$(hp_busybox 2>/dev/null)
  if [ -n "$bb" ] && [ -x "$bb" ]; then
    out=$("$bb" timeout -s KILL 19 /system/bin/sh "$LIVE/bin/app-config.sh" list 2>/dev/null)
  else
    out=$(/system/bin/sh "$LIVE/bin/app-config.sh" list 2>/dev/null)
  fi
  rc=$?
  case "$rc" in 124|137) fail E_TIMEOUT "应用列表读取超时" 1 ;; esac
  if [ "$rc" -ne 0 ] || [ -z "$out" ]; then fail E_BACKEND "应用配置后端不可用" 1; fi
  case "$out" in
    *'"ok":true'*) printf '%s\n' "$out" ;;
    *) fail E_BACKEND "应用配置后端返回无效响应" 1 ;;
  esac
}

# 0 installed, 1 not installed, 2 backend/timeout error.
pm_installed() {
  local bb out rc
  bb=$(hp_busybox 2>/dev/null)
  if [ -n "$bb" ] && [ -x "$bb" ]; then
    out=$("$bb" timeout -s KILL 6 /system/bin/pm path "$1" 2>/dev/null)
  else
    out=$(/system/bin/pm path "$1" 2>/dev/null)
  fi
  rc=$?
  case "$out" in package:*) return 0 ;; esac
  case "$rc" in
    0|1) return 1 ;;
    124|137|126|127) return 2 ;;
    *) return 2 ;;
  esac
}

# Read back one per-app entry from Scene's real XML via the fixed helper.
# Output is the configured mode (stdout) on 0; rc 1 = absent; rc 2 = DB
# unavailable/unreadable.  Sets global APP_CFG_OUT.
read_app_cfg() {
  APP_CFG_OUT=$(/system/bin/sh "$LIVE/bin/app-config.sh" mode "$1" 2>/dev/null)
  return $?
}

camera_boost_active() {
  local eff
  [ -e "$STATE/camera.active" ] && return 0
  eff=$(hp_effective_mode 2>/dev/null | head -n 1)
  [ "$eff" = "camera:boost" ] && return 0
  if command -v hp_camera_is_active_now >/dev/null 2>&1; then
    hp_camera_is_active_now >/dev/null 2>&1 && return 0
  fi
  return 1
}

read_record_status() {
  REC_STATUS=$(/system/bin/sh "$LIVE/bin/power-recorder.sh" status 2>/dev/null)
  return $?
}

# ---------------------------------------------------------------------------
# v2.4.1 read-only snapshot/stream helpers.  These functions never acquire the
# write lock; snapshots only observe it and return E_BUSY when it is present.
# ---------------------------------------------------------------------------
stream_cleanup() {
  if [ -n "${STREAM_MARK:-}" ]; then
    rm -f -- "$STREAM_MARK" 2>/dev/null || :
  fi
}

stream_on_signal() {
  trap - HUP INT TERM
  if [ -z "${STREAM_BYE_SENT:-}" ] && [ -n "${STREAM_ID:-}" ]; then
    STREAM_BYE_SENT=1
    printf '{"v":1,"type":"bye","stream":"%s","reason":"fatal"}\n' "$STREAM_ID"
  fi
  exit 1
}

stream_finish() {
  local reason=$1 rc=$2
  trap - HUP INT TERM
  if [ -z "${STREAM_BYE_SENT:-}" ]; then
    STREAM_BYE_SENT=1
    printf '{"v":1,"type":"bye","stream":"%s","reason":"%s"}\n' "$STREAM_ID" "$reason"
  fi
  exit "$rc"
}

stream_sleep_ms() {
  local ms=$1 sec frac
  sec=$((ms / 1000))
  frac=$((ms % 1000))
  frac=$(printf '%03d' "$frac")
  sleep "${sec}.${frac}" 2>/dev/null || sleep 0.15 2>/dev/null || sleep 1 2>/dev/null || :
}

stream_make_id() {
  local wall rand
  wall=$(hp_now_ms 2>/dev/null | head -n 1 | tr -cd '0-9')
  if [ -z "$wall" ] || [ "${#wall}" -lt 10 ] || [ "${#wall}" -gt 16 ]; then
    wall=$(date +%s 2>/dev/null | tr -cd '0-9')
    [ -n "$wall" ] || wall=0
    wall=$((wall * 1000))
    if [ "${#wall}" -lt 10 ] || [ "${#wall}" -gt 16 ]; then
      wall=1000000000000
    fi
  fi
  rand=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -cd 'a-f0-9' | cut -c 1-8)
  if [ "${#rand}" -lt 4 ]; then
    rand=$(printf '%04x%04x' "$$" "$((wall % 65536))" 2>/dev/null | cut -c 1-8)
  fi
  [ "${#rand}" -ge 4 ] || rand=0000
  printf 'st-%s-%s-%s\n' "$wall" "$$" "$rand"
}

stream_emit_modes() {
  local mr mg
  mr=$(snap_read_rev 2>/dev/null)
  case "$mr" in ''|*[!0-9]*) mr=0 ;; esac
  mg=$(snap_wall_ms 2>/dev/null) || mg=0
  STREAM_SEQ=$((STREAM_SEQ + 1))
  printf '{"v":1,"type":"modes","seq":%s,"stream":"%s","rev":%s,"generatedAtMs":%s,"modesDigest":"%s","modes":%s}\n' \
    "$STREAM_SEQ" "$STREAM_ID" "$mr" "$mg" "$SNAP_MODES_DIGEST" "$SNAP_MODES_JSON"
}

stream_emit_error() {
  STREAM_SEQ=$((STREAM_SEQ + 1))
  printf '{"v":1,"type":"error","stream":"%s","seq":%s,"scope":"%s","message":"%s"}\n' \
    "$STREAM_ID" "$STREAM_SEQ" "$1" "$2"
}

stream_sync_modes() {
  if [ "$SNAP_MODES_OK" = 1 ]; then
    if [ "$SNAP_MODES_DIGEST" != "$STREAM_DIGEST" ]; then
      stream_emit_modes
      STREAM_DIGEST=$SNAP_MODES_DIGEST
      STREAM_MODES_ERROR=0
    fi
  else
    if [ -n "$STREAM_DIGEST" ] || [ "$STREAM_MODES_ERROR" = 0 ]; then
      stream_emit_error "modes" "模式元数据暂不可用"
      STREAM_MODES_ERROR=1
    fi
    STREAM_DIGEST=""
  fi
}

stream_emit_snapshot() {
  local reason=$1 digest_json=null
  if [ "$SNAP_MODES_OK" = 1 ] && [ -n "$SNAP_MODES_DIGEST" ]; then
    digest_json="\"$SNAP_MODES_DIGEST\""
  fi
  STREAM_SEQ=$((STREAM_SEQ + 1))
  printf '{"v":1,"type":"snapshot","seq":%s,"stream":"%s","rev":%s,"generatedAtMs":%s,"uptimeMs":%s,"reason":"%s","modesDigest":%s,%s}\n' \
    "$STREAM_SEQ" "$STREAM_ID" "$SNAP_REV" "$SNAP_GENERATED_AT_MS" "$SNAP_UPTIME_MS" "$reason" "$digest_json" "$SNAP_FIELDS$SNAP_V242_FIELDS"
}

stream_run() {
  local profile=$1 interval lease start_mono rc now remain until wait_ms behind ov
  case "$profile" in
    screen) interval=4000 ;;
    apps) interval=6000 ;;
    power) interval=2000 ;;
    *) return 2 ;;
  esac
  lease=20000
  # Test-only overrides.  With neither variable set the production cadence and
  # lease are exactly the protocol defaults; hello reports the effective values.
  ov=${HP_STREAM_INTERVAL_MS:-}
  case "$ov" in
    ''|*[!0-9]*) ;;
    *)
      ov=${ov#"${ov%%[!0]*}"}
      if [ -n "$ov" ] && [ "${#ov}" -le 9 ]; then interval=$ov; fi
      ;;
  esac
  ov=${HP_STREAM_LEASE_MS:-}
  case "$ov" in
    ''|*[!0-9]*) ;;
    *)
      ov=${ov#"${ov%%[!0]*}"}
      if [ -n "$ov" ] && [ "${#ov}" -le 9 ]; then lease=$ov; fi
      ;;
  esac
  [ -r "$LIVE/bin/state-snapshot.sh" ] || fail E_BACKEND "只读快照后端不可用" 1
  HP_STATE_SNAPSHOT_SOURCED=1
  . "$LIVE/bin/state-snapshot.sh" || fail E_BACKEND "只读快照后端不可用" 1

  STREAM_ID=$(stream_make_id)
  STREAM_MARK="$STATE/stream-aborts/$STREAM_ID"
  STREAM_SEQ=0
  STREAM_DIGEST=""
  STREAM_MODES_ERROR=0
  STREAM_SNAPSHOT_SENT=0
  STREAM_BYE_SENT=""
  start_mono=$(snap_mono_ms 2>/dev/null)
  if [ -z "$start_mono" ]; then
    printf '%s\n' '{"ok":false,"error":"单调时钟不可用","code":"E_BACKEND"}'
    exit 1
  fi
  trap 'stream_cleanup' EXIT
  trap 'stream_on_signal' HUP INT TERM
  next_tick=$((start_mono + interval))
  deadline=$((start_mono + lease))
  printf '{"v":1,"type":"hello","stream":"%s","profile":"%s","intervalMs":%s,"leaseMs":%s,"features":["readonly-snapshot"]}\n' \
    "$STREAM_ID" "$profile" "$interval" "$lease"

  if [ -e "$STREAM_MARK" ]; then stream_finish "aborted" 0; fi
  now=$(snap_mono_ms 2>/dev/null) || stream_finish "fatal" 1
  if [ "$now" -ge "$deadline" ]; then stream_finish "lease-expired" 0; fi

  # Deliver current modes immediately after hello.  The metrics collector reads
  # metadata again, so a change/recovery before the first snapshot is emitted
  # as another modes/error frame by stream_sync_modes below.
  snap_read_modes 2>/dev/null || :
  stream_sync_modes

  snap_collect
  rc=$?
  if [ "$rc" -eq 3 ]; then
    # A writer is active: skip metrics.  Re-read metadata in case it changed
    # during the busy check; identical digest emits no duplicate frame.
    snap_read_modes 2>/dev/null || :
  fi
  if [ -e "$STREAM_MARK" ]; then stream_finish "aborted" 0; fi
  now=$(snap_mono_ms 2>/dev/null) || stream_finish "fatal" 1
  if [ "$now" -ge "$deadline" ]; then stream_finish "lease-expired" 0; fi
  stream_sync_modes
  case "$rc" in
    0)
      stream_emit_snapshot "initial"
      STREAM_SNAPSHOT_SENT=1
      ;;
    3)
      : # initial logger is busy; the next unlocked tick sends reason=initial
      ;;
    *)
      stream_emit_error "snapshot" "设备快照暂不可用"
      ;;
  esac

  while :; do
    # Poll abort/lease while waiting for the next fixed-cadence tick.
    while :; do
      if [ -e "$STREAM_MARK" ]; then stream_finish "aborted" 0; fi
      now=$(snap_mono_ms 2>/dev/null) || stream_finish "fatal" 1
      if [ "$now" -ge "$deadline" ]; then stream_finish "lease-expired" 0; fi
      if [ "$now" -ge "$next_tick" ]; then break; fi
      remain=$((deadline - now))
      until=$((next_tick - now))
      wait_ms=$remain
      [ "$until" -lt "$wait_ms" ] && wait_ms=$until
      [ "$wait_ms" -gt 150 ] && wait_ms=150
      [ "$wait_ms" -gt 0 ] || wait_ms=1
      stream_sleep_ms "$wait_ms"
    done
    now=$(snap_mono_ms 2>/dev/null) || stream_finish "fatal" 1
    if [ "$now" -ge "$deadline" ]; then stream_finish "lease-expired" 0; fi
    if [ "$now" -ge "$next_tick" ]; then
      # Skip any deadlines that were missed while a collection was slow.
      behind=$(((now - next_tick) / interval + 1))
      next_tick=$((next_tick + behind * interval))
    fi

    snap_collect
    rc=$?
    if [ -e "$STREAM_MARK" ]; then stream_finish "aborted" 0; fi
    now=$(snap_mono_ms 2>/dev/null) || stream_finish "fatal" 1
    if [ "$now" -ge "$deadline" ]; then stream_finish "lease-expired" 0; fi
    case "$rc" in
      0)
        stream_sync_modes
        if [ "$STREAM_SNAPSHOT_SENT" = 1 ]; then
          stream_emit_snapshot "tick"
        else
          stream_emit_snapshot "initial"
          STREAM_SNAPSHOT_SENT=1
        fi
        ;;
      3)
        : # write lock present: skip this tick without emitting any frame
        ;;
      *)
        stream_sync_modes
        stream_emit_error "snapshot" "设备快照暂不可用"
        ;;
    esac
  done
}

cmd="${1:-}"
[ -n "$cmd" ] || fail E_USAGE "缺少命令" 2
shift || :

case "$cmd" in
  overview)
    [ "$#" -eq 0 ] || fail E_USAGE "overview 不接受参数" 2
    get_metrics_json overview || exit 1
    ;;

  modes-get)
    [ "$#" -eq 0 ] || fail E_USAGE "modes-get 不接受参数" 2
    get_metrics_json modes || exit 1
    ;;

  mode-set)
    [ "$#" -eq 1 ] || fail E_USAGE "用法：mode-set MODE" 2
    mode=$1
    is_mode "$mode" || fail E_USAGE "不支持的模式（仅 powersave|balance|performance|fast）" 2
    acquire_write_lock
    hp_set_mode "$mode" >/dev/null 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      fail E_APPLY "模式切换失败（错误码 $rc）" 1
    fi
    new_global=$(hp_get_mode 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_:.-')
    new_eff=$(hp_effective_mode 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_:.-')
    if [ "$new_global" != "$mode" ]; then
      fail E_READBACK "模式读回不一致（请求 $mode，实际 ${new_global:-unavailable}）" 1
    fi
    [ -n "$new_eff" ] || fail E_READBACK "有效模式读回为空" 1
    printf '{"ok":true,"action":"mode-set","message":"已切换并读回","globalMode":%s,"effectiveMode":%s}\n' \
      "$(json_quote "$new_global")" "$(json_quote "$new_eff")"
    ;;

  core-set)
    [ "$#" -eq 2 ] || fail E_USAGE "用法：core-set 6|7 0|1" 2
    core=$1
    val=$2
    case "$core" in 6|7) ;; *) fail E_USAGE "核心只允许 6 或 7" 2 ;; esac
    case "$val" in 0|1) ;; *) fail E_USAGE "核心状态只允许 0 或 1" 2 ;; esac
    acquire_write_lock
    if camera_boost_active; then
      fail E_CAMERA_BUSY "相机增强中：白名单接管，暂停切换核心" 1
    fi
    hp_set_single_core "$core" "$val" >/dev/null 2>&1
    set_rc=$?
    node="/sys/devices/system/cpu/cpu$core/online"
    actual=$(head -n 1 "$node" 2>/dev/null | tr -d ' \t\r\n')
    if [ "$actual" != "$val" ]; then
      actual_json=null
      case "$actual" in 0|1) actual_json=$actual ;; esac
      printf '{"ok":false,"error":%s,"code":"E_READBACK","actual":%s,"requested":%s}\n' \
        "$(json_quote "核心 $core 读回不一致（请求 $val，实际 ${actual:-unavailable}，调用码 $set_rc）")" \
        "$actual_json" "$val"
      exit 1
    fi
    printf '{"ok":true,"action":"core-set","core":%s,"requested":%s,"online":%s,"message":"已切换并读回"}\n' "$core" "$val" "$actual"
    ;;

  reapply)
    [ "$#" -eq 0 ] || fail E_USAGE "reapply 不接受参数" 2
    acquire_write_lock
    touch "$STATE/reapply.request" 2>/dev/null || fail E_APPLY "无法写入重新应用请求" 1
    printf '{"ok":true,"action":"reapply","message":"已请求重新应用，稍后读取状态确认"}\n'
    ;;

  apps-list)
    [ "$#" -eq 0 ] || fail E_USAGE "apps-list 不接受参数" 2
    list_apps
    ;;

  app-mode-set)
    [ "$#" -eq 2 ] || fail E_USAGE "用法：app-mode-set PKG MODE" 2
    pkg=$1
    mode=$2
    is_pkg "$pkg" || fail E_PKG "包名格式无效" 2
    is_mode "$mode" || fail E_USAGE "不支持的应用模式（仅 powersave|balance|performance|fast）" 2
    acquire_write_lock
    pm_installed "$pkg"
    irc=$?
    if [ "$irc" -eq 1 ]; then fail E_APP_NOT_FOUND "应用未安装" 1; fi
    if [ "$irc" -eq 2 ]; then fail E_BACKEND "无法确认应用安装状态" 1; fi
    hp_set_app_mode "$pkg" "$mode" >/dev/null 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      case "$rc" in
        2) fail E_DATABASE "应用配置数据库不可用，写入失败" 1 ;;
        3) fail E_BUSY "应用配置正在被其他操作占用" 3 ;;
        *) fail E_APPLY "应用模式写入失败（错误码 $rc）" 1 ;;
      esac
    fi
    read_app_cfg "$pkg"
    rrc=$?
    if [ "$rrc" -eq 2 ]; then fail E_READBACK "无法读回应用配置数据库" 1; fi
    if [ "$rrc" -ne 0 ]; then fail E_READBACK "应用模式写入后未在数据库中找到" 1; fi
    if [ "$APP_CFG_OUT" != "$mode" ]; then
      fail E_READBACK "应用模式读回不一致（请求 $mode，实际 ${APP_CFG_OUT:-unavailable}）" 1
    fi
    printf '{"ok":true,"action":"app-mode-set","package":%s,"configuredMode":%s,"message":"已写入并读回应用模式"}\n' \
      "$(json_quote "$pkg")" "$(json_quote "$APP_CFG_OUT")"
    ;;

  app-mode-clear)
    [ "$#" -eq 1 ] || fail E_USAGE "用法：app-mode-clear PKG" 2
    pkg=$1
    is_pkg "$pkg" || fail E_PKG "包名格式无效" 2
    acquire_write_lock
    pm_installed "$pkg"
    irc=$?
    if [ "$irc" -eq 1 ]; then fail E_APP_NOT_FOUND "应用未安装" 1; fi
    if [ "$irc" -eq 2 ]; then fail E_BACKEND "无法确认应用安装状态" 1; fi
    hp_clear_app_mode "$pkg" >/dev/null 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      case "$rc" in
        2) fail E_DATABASE "应用配置数据库不可用，清除失败" 1 ;;
        3) fail E_BUSY "应用配置正在被其他操作占用" 3 ;;
        *) fail E_APPLY "应用模式清除失败（错误码 $rc）" 1 ;;
      esac
    fi
    read_app_cfg "$pkg"
    rrc=$?
    if [ "$rrc" -eq 2 ]; then fail E_READBACK "无法读回应用配置数据库" 1; fi
    if [ "$rrc" -eq 0 ]; then
      fail E_READBACK "应用模式仍存在，清除未生效（实际 ${APP_CFG_OUT:-unavailable}）" 1
    fi
    printf '{"ok":true,"action":"app-mode-clear","package":%s,"configuredMode":null,"message":"已清除并确认移除应用模式"}\n' \
      "$(json_quote "$pkg")"
    ;;

  power-live)
    [ "$#" -eq 0 ] || fail E_USAGE "power-live 不接受参数" 2
    get_metrics_json overview || exit 1
    ;;

  snapshot)
    [ "$#" -eq 0 ] || fail E_USAGE "snapshot 不接受参数" 2
    out=$(/system/bin/sh "$LIVE/bin/state-snapshot.sh" snapshot 2>/dev/null)
    out_rc=$?
    if [ -z "$out" ]; then fail E_BACKEND "快照后端暂不可用" 1; fi
    case "$out" in
      *'"ok":true'*)
        if [ "$out_rc" -ne 0 ]; then fail E_BACKEND "快照后端暂不可用" 1; fi
        printf '%s\n' "$out"
        ;;
      *'"ok":false'*)
        printf '%s\n' "$out"
        exit "$out_rc"
        ;;
      *)
        fail E_BACKEND "快照后端返回无效响应" 1
        ;;
    esac
    ;;

  stream)
    [ "$#" -eq 1 ] || fail E_USAGE "用法：stream screen|apps|power" 2
    case "$1" in
      screen|apps|power) ;;
      *) fail E_USAGE "流类型只允许 screen、apps 或 power" 2 ;;
    esac
    stream_run "$1"
    ;;

  stream-abort)
    [ "$#" -eq 1 ] || fail E_USAGE "用法：stream-abort ID" 2
    sid=$1
    case "$sid" in
      *'
'*) fail E_USAGE "流标识格式无效" 2 ;;
    esac
    if ! printf '%s' "$sid" | LC_ALL=C grep -Eqx 'st-[0-9]{10,16}-[0-9]+-[a-z0-9]{4,8}'; then
      fail E_USAGE "流标识格式无效" 2
    fi
    ( umask 077; mkdir -p "$STATE/stream-aborts" && : > "$STATE/stream-aborts/$sid" ) 2>/dev/null || \
      fail E_BACKEND "无法记录流中止请求" 1
    printf '{"ok":true,"action":"stream-abort","stream":"%s","message":"已记录流中止请求"}\n' "$sid"
    ;;

  record-start)
    [ "$#" -eq 1 ] || fail E_USAGE "用法：record-start 1|2|5" 2
    interval=$1
    case "$interval" in 1|2|5) ;; *) fail E_USAGE "采样间隔只允许 1、2 或 5 秒" 2 ;; esac
    acquire_write_lock
    out=$(/system/bin/sh "$LIVE/bin/power-recorder.sh" start "$interval" 2>/dev/null)
    rc=$?
    if [ "$rc" -ne 0 ]; then
      case "$out" in *E_BUSY*) fail E_BUSY "功耗记录器忙" 3 ;; esac
      case "$rc" in 3) fail E_BUSY "功耗记录器忙" 3 ;; esac
      fail E_RECORDER "启动功耗记录失败" 1
    fi
    read_record_status
    src=$?
    if [ "$src" -ne 0 ] || [ -z "$REC_STATUS" ]; then fail E_BACKEND "功耗记录器状态不可用" 1; fi
    case "$REC_STATUS" in
      *'"ok":true'*'"recording":true'*) ;;
      *) fail E_READBACK "功耗记录器启动后状态未确认" 1 ;;
    esac
    printf '{"ok":true,"action":"record-start","recording":true,"interval":%s,"message":"已开始记录功耗"}\n' "$interval"
    ;;

  record-stop)
    [ "$#" -eq 0 ] || fail E_USAGE "record-stop 不接受参数" 2
    acquire_write_lock
    /system/bin/sh "$LIVE/bin/power-recorder.sh" stop >/dev/null 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      case "$rc" in 3) fail E_BUSY "功耗记录器忙，请稍后重试" 3 ;; esac
      fail E_RECORDER "停止功耗记录失败" 1
    fi
    read_record_status
    src=$?
    if [ "$src" -ne 0 ] || [ -z "$REC_STATUS" ]; then fail E_BACKEND "功耗记录器状态不可用" 1; fi
    case "$REC_STATUS" in
      *'"recording":false'*) ;;
      *) fail E_READBACK "功耗记录器停止后仍在运行" 1 ;;
    esac
    printf '{"ok":true,"action":"record-stop","recording":false,"message":"已停止记录功耗"}\n'
    ;;

  record-clear)
    [ "$#" -eq 0 ] || fail E_USAGE "record-clear 不接受参数" 2
    acquire_write_lock
    read_record_status
    src=$?
    if [ "$src" -ne 0 ] || [ -z "$REC_STATUS" ]; then fail E_BACKEND "功耗记录器状态不可用" 1; fi
    case "$REC_STATUS" in
      *'"recording":true'*) fail E_BUSY "正在记录，请先停止再清空" 3 ;;
    esac
    /system/bin/sh "$LIVE/bin/power-recorder.sh" cancel >/dev/null 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      case "$rc" in 3) fail E_BUSY "功耗记录器忙，请稍后重试" 3 ;; esac
      fail E_RECORDER "清空功耗记录失败" 1
    fi
    printf '{"ok":true,"action":"record-clear","recording":false,"message":"已清空功耗记录"}\n'
    ;;

  record-status)
    [ "$#" -eq 0 ] || fail E_USAGE "record-status 不接受参数" 2
    read_record_status
    rc=$?
    if [ "$rc" -ne 0 ] || [ -z "$REC_STATUS" ]; then fail E_BACKEND "功耗记录器状态不可用" 1; fi
    case "$REC_STATUS" in
      *'"ok":true'*) printf '%s\n' "$REC_STATUS" ;;
      *) fail E_BACKEND "功耗记录器状态响应无效" 1 ;;
    esac
    ;;

  record-read)
    if [ "$#" -eq 0 ]; then
      tail_n=60
    elif [ "$#" -eq 1 ]; then
      tail_n=$1
    else
      fail E_USAGE "record-read 只接受一个 TAIL 参数" 2
    fi
    is_uint "$tail_n" || fail E_USAGE "TAIL 必须是 1..7200 的整数" 2
    # Strip leading zeros without non-POSIX base# arithmetic.
    tail_n=${tail_n#"${tail_n%%[!0]*}"}
    [ -n "$tail_n" ] || tail_n=0
    if [ "$tail_n" -lt 1 ] || [ "$tail_n" -gt 7200 ]; then
      fail E_USAGE "TAIL 必须是 1..7200 的整数" 2
    fi
    csv="${HP_POWER_CSV:-/data/local/tmp/hp_scene_power.csv}"
    header='epoch_ms,status,capacity,voltage_uv,current_ua,power_mw,battery_milli_c,soc_milli_c,ddr_hz,gpu_index,mode,foreground'
    if [ ! -r "$csv" ]; then
      printf '{"ok":true,"lines":[],"count":0}\n'
      exit 0
    fi
    awk -v n="$tail_n" -v hdr="$header" '
      function esc(s) {
        gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s)
        gsub(/\t/, "\\t", s); gsub(/\r/, "\\r", s)
        return s
      }
      {
        line=$0; sub(/\r$/, "", line)
        if (line=="") next
        if (line==hdr) next
        d++; rec[d]=line
      }
      END {
        start=1
        if (d>n) start=d-n+1
        printf "{\"ok\":true,\"lines\":[\"%s\"", esc(hdr)
        c=0
        for (i=start; i<=d; i++) { printf ",\"%s\"", esc(rec[i]); c++ }
        printf "],\"count\":%d}\n", c
      }
    ' "$csv" 2>/dev/null
    ;;

  logs-read)
    [ "$#" -eq 0 ] || fail E_USAGE "logs-read 不接受参数" 2
    if [ -z "${LOG:-}" ] || [ ! -r "$LOG" ]; then
      printf '{"ok":true,"lines":[]}\n'
      exit 0
    fi
    # Byte-oriented length keeps the response within the 64 KiB transport
    # budget even when log lines contain multibyte UTF-8 text.
    tail -n 200 "$LOG" 2>/dev/null | LC_ALL=C awk '
      function esc(s) {
        gsub(/[[:cntrl:]]/, "", s)
        gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s)
        return s
      }
      {
        s=esc($0); lines[NR]=s; bytes += length(s) + 4
      }
      END {
        start=1
        while (start <= NR && bytes > 60000) { bytes -= length(lines[start]) + 4; start++ }
        printf "{\"ok\":true,\"lines\":["
        first=1
        for (i=start; i<=NR; i++) {
          if (!first) printf ","
          printf "\"%s\"", lines[i]
          first=0
        }
        printf "]}\n"
      }
    '
    ;;

  # ---- v2.4.2 read-only observability (08 §8 / §13.2) ----
  governor-status)
    [ "$#" -eq 0 ] || fail E_USAGE "governor-status 不接受参数" 2
    out=$(/system/bin/sh "$LIVE/bin/v242/governor.sh" status 2>/dev/null)
    [ -n "$out" ] || out='{"schema":1,"enabled":false,"level":0,"ceiling":"pedestal","reason":"never"}'
    printf '%s\n' "$out"
    ;;
  decision-status)
    [ "$#" -eq 0 ] || fail E_USAGE "decision-status 不接受参数" 2
    if [ -s "$STATE/decision.json" ]; then cat "$STATE/decision.json"; else printf '%s\n' '{"schema":1,"seq":0,"desired":{"mode":"unknown","source":"global"},"governor":{"level":0,"ceiling":"pedestal","effective":"unknown"},"backend":"native","apply":{"ok":false}}'; fi
    ;;
  rules-status)
    [ "$#" -eq 0 ] || fail E_USAGE "rules-status 不接受参数" 2
    if [ -r "$LIVE/config/user-rules.json" ]; then printf '%s\n' '{"ok":true,"rules":'; cat "$LIVE/config/user-rules.json"; printf '}\n'; else printf '%s\n' '{"ok":true,"rules":null}'; fi
    ;;
  dev-status)
    [ "$#" -eq 0 ] || fail E_USAGE "dev-status 不接受参数" 2
    if [ -s "$STATE/dev-trial.json" ]; then printf '{"ok":true,"trial":true,"detail":'; cat "$STATE/dev-trial.json"; printf '}\n'; else printf '%s\n' '{"ok":true,"trial":false,"detail":null}'; fi
    ;;
  manage-status)
    [ "$#" -eq 0 ] || fail E_USAGE "manage-status 不接受参数" 2
    mm=$(/system/bin/sh "$LIVE/bin/v242/manage.sh" manage-status 2>/dev/null | tr '\n' ' ')
    printf '{"ok":true,"action":"manage-status","detail":%s}\n' "$(json_quote "$mm")"
    ;;
  manage-off)
    [ "$#" -eq 0 ] || fail E_USAGE "manage-off 不接受参数" 2
    acquire_write_lock
    /system/bin/sh "$LIVE/bin/v242/manage.sh" manage-off >/dev/null 2>&1 || fail E_APPLY "退出托管失败" 1
    printf '%s\n' '{"ok":true,"action":"manage-off"}'
    ;;
  manage-on)
    [ "$#" -eq 0 ] || fail E_USAGE "manage-on 不接受参数" 2
    acquire_write_lock
    /system/bin/sh "$LIVE/bin/v242/manage.sh" manage-on >/dev/null 2>&1 || fail E_APPLY "恢复托管失败" 1
    printf '%s\n' '{"ok":true,"action":"manage-on"}'
    ;;
  dev-on)
    [ "$#" -eq 0 ] || fail E_USAGE "dev-on 不接受参数" 2
    acquire_write_lock
    [ -f "$LIVE/config/v242.conf" ] || fail E_BACKEND "缺少 v242.conf" 1
    sed -i 's/^DEV_MODE=.*/DEV_MODE=1/' "$LIVE/config/v242.conf" 2>/dev/null || fail E_APPLY "启用开发者模式失败" 1
    printf '%s\n' '{"ok":true,"action":"dev-on","dev":true}'
    ;;

  # ---- v2.4.2 WebUI write-side actions (fixed argv; never a shell string) ----
  rules-save)
    [ "$#" -eq 1 ] || fail E_USAGE "rules-save 需要 1 个 base64 JSON 参数" 2
    acquire_write_lock
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" rules-save "$1" --live "$LIVE" || exit $?
    ;;
  rules-clear)
    [ "$#" -eq 0 ] || fail E_USAGE "rules-clear 不接受参数" 2
    acquire_write_lock
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" rules-clear --live "$LIVE" || exit $?
    ;;
  dev-profiles)
    [ "$#" -eq 0 ] || fail E_USAGE "dev-profiles 不接受参数" 2
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" dev-profiles --live "$LIVE" || exit $?
    ;;
  dev-save)
    [ "$#" -eq 1 ] || fail E_USAGE "dev-save 需要 1 个 base64 JSON 参数" 2
    acquire_write_lock
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" dev-save "$1" --live "$LIVE" || exit $?
    ;;
  dev-trial)
    [ "$#" -eq 1 ] || fail E_USAGE "dev-trial 需要 1 个 base64 JSON 参数" 2
    acquire_write_lock
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" dev-trial "$1" --live "$LIVE" || exit $?
    ;;
  dev-lock)
    [ "$#" -eq 1 ] || fail E_USAGE "dev-lock 需要 1 个 base64 JSON 参数" 2
    acquire_write_lock
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" dev-lock "$1" --live "$LIVE" || exit $?
    ;;
  dev-restore)
    [ "$#" -eq 0 ] || fail E_USAGE "dev-restore 不接受参数" 2
    acquire_write_lock
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" dev-restore --live "$LIVE" || exit $?
    ;;
  compat-notice)
    [ "$#" -eq 0 ] || fail E_USAGE "compat-notice 不接受参数" 2
    HP_LIVE="$LIVE" python3 "$LIVE/tools/v242_webui_admin.py" compat-notice --live "$LIVE" || exit $?
    ;;

  *)
    fail E_USAGE "未知命令" 2
    ;;
esac
exit 0
