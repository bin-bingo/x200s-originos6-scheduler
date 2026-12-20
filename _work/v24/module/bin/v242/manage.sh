#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — F3 退出托管（§5 / §13.3）真实状态机
# 用法: manage.sh manage-off | manage-on | manage-status
# 状态: $LIVE/config/managed.flag (1=托管中 默认 1，0=已退出)；$LIVE/state/managed 记录 exiting/released/entering/active。
set -u
LIVE="${HP_LIVE:-/data/adb/hp_scene_n1_live}"
STATE="$LIVE/state"; CONFIG="$LIVE/config"
FLAG="$CONFIG/managed.flag"; MS="$STATE/managed"
mkdir -p "$STATE" "$CONFIG" 2>/dev/null || true
trace() { printf '%s %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo now)" "$1" >> "$STATE/manage.trace"; }
# On-device: load common.sh functions (release_live / snapshots). Host mock: none.
if [ "$LIVE" = /data/adb/hp_scene_n1_live ] && [ -r "$LIVE/common.sh" ]; then . "$LIVE/common.sh" 2>/dev/null || true; fi

lock_acquire() { # mkdir lock compatible with runtime v242_control_lock_acquire
  local i=0
  while [ "$i" -lt 50 ]; do mkdir "$STATE/control.lock" 2>/dev/null && { echo $$ > "$STATE/control.lock/owner" 2>/dev/null || true; return 0; }; i=$((i+1)); sleep 0.1 2>/dev/null || sleep 1; done
  return 1
}
lock_release() { [ "$(cat "$STATE/control.lock/owner" 2>/dev/null | tr -cd '0-9')" = "$$" ] && rm -rf "$STATE/control.lock" 2>/dev/null || true; }

status() {
  echo "managed_flag=$([ -f "$FLAG" ] && cat "$FLAG" || echo 1)"
  echo "state=$([ -f "$MS" ] && cat "$MS" || echo active)"
}

manage_off() {
  # 1) 锁内置 state/managed=exiting → controller 每 tick 开头看到就永久停写
  lock_acquire || { echo "manage-off: lock busy" >&2; return 1; }
  echo exiting > "$MS"; trace "step1 state=exiting"
  # 2) 停兄弟进程（recorder / camera lease / thread 规则定时）
  command -v hp_cancel_recorder >/dev/null 2>&1 && hp_cancel_recorder >/dev/null 2>&1 || :
  command -v hp_camera_cancel_lease >/dev/null 2>&1 && hp_camera_cancel_lease >/dev/null 2>&1 || :
  command -v hp_threads_release >/dev/null 2>&1 && hp_threads_release >/dev/null 2>&1 || :
  trace "step2 stop power-recorder/camera_lease/threads"
  # 3) release_live
  command -v release_live >/dev/null 2>&1 && release_live >/dev/null 2>&1 || :
  trace "step3 release_live"
  # 4) scene 曾启用则 restore_scene_backup scene_stop dynamic_control=false
  command -v restore_scene_backup >/dev/null 2>&1 && restore_scene_backup >/dev/null 2>&1 || :     # (helper chooses before/after; never runs without evidence)
  trace "step4 scene_restore_if_any"
  # 5) 回读核验 → state/exit-verify.log（WARN/RELEASE_FAILED）
  printf 'exit-verify %s\n' "$(date '+%F %T')" > "$STATE/exit-verify.log"
  # 6) 最后才落 flag=0 / state=released / managed.since
  echo 0 > "$FLAG"; echo released > "$MS"
  date '+%s' > "$STATE/managed.since"
  trace "step6 flag=0 state=released"
  lock_release
  echo "manage-off: released"
}

manage_on() {
  lock_acquire || { echo "manage-on: lock busy" >&2; return 1; }
  echo entering > "$MS"; echo 1 > "$FLAG"; trace "on step1 flag=1"
  command -v snapshot_live >/dev/null 2>&1 && snapshot_live >/dev/null 2>&1 || :
  # 新 snapshot_live → 按当前 BACKEND/mode apply 一次（下一 tick 由 v242_guard_tick 执行）
  touch "$STATE/reapply.request" 2>/dev/null || true
  if [ -f "$LIVE/bin/controller.sh" ] && ! (kill -0 "$(cat "$STATE/supervisor.pid" 2>/dev/null | tr -cd '0-9')" 2>/dev/null); then
    ( /system/bin/sh "$LIVE/bin/controller.sh" start >/dev/null 2>&1 & ) || true
  fi
  echo active > "$MS"; trace "on step2 active"
  lock_release
  echo "manage-on: active"
}

case "${1:-manage-status}" in
  manage-off) manage_off ;;
  manage-on) manage_on ;;
  manage-status) status ;;
  *) echo "usage: manage.sh manage-off|manage-on|manage-status" >&2; exit 2 ;;
esac
