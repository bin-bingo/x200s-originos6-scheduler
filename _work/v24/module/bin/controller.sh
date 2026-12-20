#!/system/bin/sh
LIVE=/data/adb/hp_scene_n1_live
[ -f "$LIVE/common.sh" ] || exit 0
. "$LIVE/common.sh"
mkdir -p "$STATE"; chmod 700 "$STATE"
removed() { [ -e "$ACTIVE/remove" ] || [ -e "$STAGED/remove" ] || { [ ! -d "$ACTIVE" ] && [ ! -d "$STAGED" ]; }; }
disabled() { [ -e "$ACTIVE/disable" ] || [ -e "$STAGED/disable" ]; }
downgrade_shutdown() {
 # An older module's launch script has no v2.4 migration hook: it only sends
 # stopping. Normalize the camera scope and release all owned state before it
 # takes over. Our own update writes stop-reason=upgrade and skips this path.
 [ "$(cat "$STATE/stop-reason" 2>/dev/null)" = upgrade ] && return 0
 local ok=0 curbase
 hp_cancel_recorder || ok=1
 hp_camera_cancel_lease
 if [ -f "$SCENE/shared_prefs/powercfg.xml" ]; then
  curbase=$(cat "$STATE/camera.base-mode" 2>/dev/null); [ -n "$curbase" ] || curbase=$(hp_get_mode)
  case "$curbase" in powersave|balance|performance|fast|pedestal)
   pref "$SCENE/shared_prefs/powercfg.xml" string '*' "$curbase" || ok=1
  esac
 fi
 if [ -f "$SCENE/shared_prefs/global.xml" ]; then
  pref "$SCENE/shared_prefs/global.xml" boolean dynamic_control false || ok=1
  scene_stop || ok=1
 fi
 release_live || ok=1
 if [ "$ok" = 0 ]; then
  rm -f "$STATE/stopping" "$STATE/apply.retries"
  echo downgrade-stopped > "$STATE/phase"
  return 0
 fi
 # Never claim clean hand-off (or drop stopping) while an owned resource may
 # still be live; the supervisor/next pass can retry the failed cleanup.
 echo downgrade-failed > "$STATE/phase"
 log 'Downgrade cleanup incomplete; keeping stopping marker for retry' || :
 return 1
}
apply_once() {
 echo applying > "$STATE/phase"
 # v2.4.2 F1: native backend — no Scene deploy path. First tick = first apply.
 if command -v v242_should_handle >/dev/null 2>&1 && v242_should_handle; then
  echo guarding > "$STATE/phase"
  v242_guard_tick || :
  return 0
 fi
 rm -f "$STATE/camera.enter" "$STATE/camera.constrained" "$STATE/camera.repair-limit" "$STATE/camera.eas-applied"
 deploy; result=$?
 if [ "$result" = 0 ]; then
  rm -f "$STATE/apply.retries" "$STATE/apply.error"
  echo guarding > "$STATE/phase"
 else
  echo "step=$result" > "$STATE/apply.error"
  echo failed > "$STATE/phase"
  log "APPLY_FAILED step=$result; will retry automatically"
 fi
}
# Recorder lifetime is owned by its own request/PID, never by WebUI timers.
# The reconcile operation is idempotent and is supplied by power-recorder.sh.
recorder_reconcile() {
 hp_recorder_reconcile
}
guard_tick() {
 local fg eff
 # v2.4.2 F1: the native decision chain replaces the whole legacy tick when
 # BACKEND=native (decision_select -> governor cap -> backend apply -> decision).
 if command -v v242_should_handle >/dev/null 2>&1 && v242_should_handle; then
  v242_guard_tick || :
  return 0
 fi
 fg=$(hp_foreground_package 2>/dev/null) || fg=""
 hp_camera_lease_tick "$fg" >/dev/null 2>&1 || :
 if hp_screen_off; then
  if [ ! -e "$STATE/screen.off" ]; then
   touch "$STATE/screen.off"
   if ! scene_enabled || ! native_alive; then
    hp_apply_inactive || :
   else
    # Never retain a high camera scope after display-off. If Scene has not
    # yet moved to its inactive preset, normalize using the saved base mode.
    eff=$(hp_effective_mode)
    [ "$eff" != camera:boost ] || hp_apply_inactive || :
   fi
  fi
  return 0
 fi
 [ ! -e "$STATE/screen.off" ] || rm -f "$STATE/screen.off"
 if scene_enabled && native_alive; then
  if ! hp_auto_enabled; then
   hp_repair_native || :
  else
   if ! apply_control; then
    fg=$(hp_now_ms); eff=$(cat "$STATE/guard-log.at" 2>/dev/null)
    case "$eff" in ''|*[!0-9]*) eff=0;; esac
    if [ $((fg-eff)) -ge 30000 ]; then
     log 'Guard node rejected'
     echo "$fg" > "$STATE/guard-log.at" || :
    fi
   fi
  fi
 else
  hp_apply_standalone || log 'Standalone guard node rejected'
 fi
}
loop_sleep() {
 local eff fg
 eff=$(hp_effective_mode)
 if hp_screen_off; then
  # Keep recorder reconciliation alive during screen-off; no foreground IPC needed.
  sleep 5
 elif hp_camera_lease_active || [ "$eff" = camera:boost ]; then
  sleep 0.3
 else
  fg=$(head -n 1 "$STATE/foreground.package" 2>/dev/null)
  if hp_is_camera_package "$fg"; then sleep 0.3; else sleep 1; fi
 fi
}
case "${1:-start}" in
 clean)
  touch "$STATE/stopping"
  for tick in $(seq 1 30); do [ "$(cat "$STATE/phase" 2>/dev/null)" != applying ] && break; sleep 1; done
  [ "$(cat "$STATE/phase" 2>/dev/null)" != applying ] || { log 'Apply still busy; supervisor will handle pending removal'; rm -f "$STATE/stopping"; exit 15; }
  if [ -r "$STATE/supervisor.pid" ]; then
   read owner < "$STATE/supervisor.pid"
   owned_pid "$owner" "$LIVE/bin/controller.sh" && [ "$owner" != $$ ] && kill -KILL "$owner" 2>/dev/null
  fi
  for tick in $(seq 1 36); do ready && break; sleep 5; done
  clean; exit $? ;;
 apply)
  touch "$STATE/reapply.request"; exit 0 ;;
 start)
  if ! mkdir "$STATE/supervisor.lock" 2>/dev/null; then
   owner=$(cat "$STATE/supervisor.pid" 2>/dev/null)
   owned_pid "$owner" "$LIVE/bin/controller.sh" && kill -0 "$owner" 2>/dev/null && exit 0
   sleep 1
   owner=$(cat "$STATE/supervisor.pid" 2>/dev/null)
   owned_pid "$owner" "$LIVE/bin/controller.sh" && kill -0 "$owner" 2>/dev/null && exit 0
   rmdir "$STATE/supervisor.lock" 2>/dev/null && mkdir "$STATE/supervisor.lock" || exit 1
  fi
  if ! isolate_controller; then
   echo failed-isolation > "$STATE/phase"
   rmdir "$STATE/supervisor.lock" 2>/dev/null
   exit 20
  fi
  echo $$ > "$STATE/supervisor.pid"
  trap 'rm -f "$STATE/supervisor.pid"; rmdir "$STATE/supervisor.lock" 2>/dev/null' EXIT
  rm -f "$STATE/stopping" "$STATE/apply.retries" "$STATE/apply.error"
  echo waiting > "$STATE/phase"
  while ! ready; do sleep 5; done
  next_rec=0
  while [ ! -e "$STATE/stopping" ]; do
   # v2.4.2 F3: managed off (flag=0) => controller idles read-only, never writes.
   if [ -f "$LIVE/config/managed.flag" ] && [ "$(cat "$LIVE/config/managed.flag" 2>/dev/null)" = 0 ]; then sleep 5; continue; fi
   if [ "$(cat "$STATE/managed" 2>/dev/null)" = exiting ]; then sleep 1; continue; fi
   date +%s > "$STATE/controller.heartbeat" 2>/dev/null || :
   if removed; then
    clean && exit 0
    log 'Cleanup failed; keeping state and retrying'
    rm -f "$STATE/stopping"; echo failed > "$STATE/phase"; sleep 5; continue
   fi
   phase=$(cat "$STATE/phase" 2>/dev/null)
    if disabled; then
     if [ "$phase" != disabled ]; then
      disable_ok=0
      hp_cancel_recorder || disable_ok=1
      hp_camera_cancel_lease
      scene_stop || disable_ok=1
      pref "$SCENE/shared_prefs/global.xml" boolean dynamic_control false || disable_ok=1
      release_live || disable_ok=1
      [ "$disable_ok" != 0 ] || echo disabled > "$STATE/phase"
     fi
   elif [ "$phase" = waiting ] || [ "$phase" = disabled ] || [ -e "$STATE/reapply.request" ]; then
    rm -f "$STATE/reapply.request" "$STATE/apply.retries" "$STATE/camera.lease" "$STATE/camera.active" "$STATE/camera.repair-limit" "$STATE/camera.constrained"
    apply_once
   elif [ "$phase" = guarding ]; then
    guard_tick
   elif [ "$phase" = engine-stopped ] && scene_enabled && native_alive; then
    echo guarding > "$STATE/phase"
   elif [ "$phase" = failed ]; then
    if scene_enabled && native_alive; then
     if ! hp_auto_enabled; then hp_repair_native || :
     elif grep -q 'Scheduler \[Daemon\] - Start' "$SCENE/files/daemon.log" 2>/dev/null; then
      log 'Native engine became ready after startup delay'; rm -f "$STATE/apply.retries" "$STATE/apply.error"; echo guarding > "$STATE/phase"
     fi
    else
     retries=$(cat "$STATE/apply.retries" 2>/dev/null)
     case "$retries" in ''|*[!0-9]*) retries=0;; esac
     if [ "$retries" -lt 12 ]; then
      echo $((retries+1)) > "$STATE/apply.retries"
      sleep 8
      [ -e "$STATE/stopping" ] || removed || disabled || apply_once
     fi
    fi
   elif [ "$phase" = paused ] && scene_enabled; then
    apply_once
    fi
    now=$(hp_now_ms)
    if ! disabled && [ "$now" -ge "$next_rec" ]; then recorder_reconcile; next_rec=$((now+30000)); fi
   if [ "$(cat "$STATE/phase" 2>/dev/null)" = guarding ]; then loop_sleep; else sleep 2; fi
  done
  downgrade_shutdown ;;
 *) exit 2 ;;
esac
