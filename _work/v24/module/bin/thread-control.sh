# Native affinity helper; Scene continues to own frequency/group policies.
hp_thread_prepare() {
  [ ! -L "$STATE/affinity-state.json" ] && [ ! -L "$STATE/thread-mode" ] || return 1
  if [ "$(cat "$STATE/thread-boot-id" 2>/dev/null)" != "$HP_BOOT_ID" ];then
    echo pending > "$STATE/thread-mode" || return 1
    echo "$HP_BOOT_ID" > "$STATE/thread-boot-id" || return 1
  fi
  # deploy calls this after stopping the old native daemon, on every install
  # and restart. A stale marker must not acknowledge a new daemon instance.
  echo pending > "$STATE/thread-mode" || return 1
  rm -f "$STATE/bootstrap-mode" "$STATE/bridge-active" "$STATE/native-repair-count"
}
hp_threads_tick() {
  # camera:boost is a temporary commercial-camera scope. Release affinity for
  # every managed app/thread first; never attach ordinary app/gallery rules.
  if [ "$(hp_effective_mode)" = camera:boost ]; then
    hp_threads_release && return 0
  fi
  "$LIVE/bin/hp-affinity" tick "$STATE" "$LIVE"
}
hp_threads_release() {
  "$LIVE/bin/hp-affinity" release "$STATE" "$LIVE"
}
hp_wait_for_mode() {
  if hp_screen_off; then
    sleep 30
  elif [ "$(hp_effective_mode)" = camera:boost ] || hp_camera_lease_active; then
    # Short bounded cadence for camera lease renewal and drop confirmation.
    sleep 0.3
  elif [ "$(hp_effective_mode)" = powersave:app ]; then
    # Scene applies state transitions immediately. The cheap guard heartbeat
    # retains a maximum two-second repair interval without a Go wait process.
    sleep 2
  else
    "$LIVE/bin/hp-affinity" wait "$STATE" "$LIVE"
  fi
}
hp_effective_mode() {
  local hp_mode
  if [ -f "$STATE/bridge-active" ];then cat "$STATE/bootstrap-mode" 2>/dev/null;return;fi
  hp_mode=$(cat "$STATE/thread-mode" 2>/dev/null)
  case "$hp_mode" in
    ''|pending) cat "$STATE/bootstrap-mode" 2>/dev/null;;
    *) echo "$hp_mode";;
  esac
}
