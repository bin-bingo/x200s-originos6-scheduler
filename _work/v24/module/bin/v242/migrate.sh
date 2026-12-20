#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — §3.4 首启迁移 + §13.1 native_takeover / scene 回滚入口
# 用法: migrate.sh once | takeover.sh native | takeover.sh scene
#   once   : v2.4.1 -> v2.4.2 first boot migration record (idempotent)
#   native : journaled scene->native takeover (fixed order, see §13.1)
#   scene  : rollback to Scene (BACKEND=scene -> stop native -> release -> Scene deploy)
set -u
LIVE="${HP_LIVE:-/data/adb/hp_scene_n1_live}"
SCENE="${SCENE:-/data/user/0/com.omarea.vtools}"
STATE="$LIVE/state"; CFG="$LIVE/config"
LOG="$STATE/migration.log"; TAKE="$STATE/takeover.json"
mkdir -p "$STATE" "$CFG" 2>/dev/null || true

_first_once() {
  [ -e "$STATE/migration.done" ] && return 0
  # 13.7: keep pre-v2.4.2 state backup before first migration
  if [ -d "$STATE" ] && [ ! -e "$STATE/pre_v242.bak.tar" ]; then
    tar -cf "$STATE/pre_v242.bak.tar" -C "$LIVE" state 2>/dev/null || true
  fi
  # legacy Scene per-app modes are exported as *candidates*, never auto-trusted.
  if [ -r "$SCENE/shared_prefs/powercfg.xml" ] 2>/dev/null || [ -r "/data/user/0/com.omarea.vtools/shared_prefs/powercfg.xml" ]; then
    cp -f "/data/user/0/com.omarea.vtools/shared_prefs/powercfg.xml" "$STATE/powercfg.v241.xml" 2>/dev/null || true
    [ -f "$CFG/user-rules.imported.json" ] || printf '%s\n' '{"schema":1,"revision":0,"rules":[],"note":"candidate-import-only; not active"}' > "$CFG/user-rules.imported.json"
  fi
  printf '{"first_boot":true,"default_backend":"native","switch_entry":"ctl.sh backend native|scene"}\n' > "$STATE/compat-notice.json"
  echo "$(date '+%F %T') first_boot v2.4.1->v2.4.2 migration=recorded default_backend=native" >> "$LOG"
  touch "$STATE/migration.done"
  return 0
}

_takeover_native() {
  # §13.1 fixed order, all under control.lock.
  local lock="$STATE/control.lock"
  mkdir "$lock" 2>/dev/null || return 1
  echo '{"from":"scene","to":"native","stage":"begin"}' > "$TAKE" 2>/dev/null
  cp -f "$STATE/global.xml" "$STATE/global.xml.v241.bak" 2>/dev/null || true
  cp -f "$STATE/powercfg.xml" "$STATE/powercfg.xml.v241.bak" 2>/dev/null || true
  echo '{"from":"scene","to":"native","stage":"stopped-scene"}' > "$TAKE"
  # Stop Scene daemon; caller may use common.sh functions if sourced.
  if command -v scene_stop >/dev/null 2>&1; then scene_stop >/dev/null 2>&1 || true; fi
  if command -v release_live >/dev/null 2>&1; then release_live >/dev/null 2>&1 || true; fi
  if [ -f "$CFG/v242.conf" ]; then sed -i 's/^BACKEND=.*/BACKEND=native/' "$CFG/v242.conf" 2>/dev/null || true; else printf 'BACKEND=native\nGOV_ENABLE=0\nDEV_MODE=0\nMANAGED=1\n' > "$CFG/v242.conf"; fi
  echo native > "$STATE/backend.last"
  echo '{"from":"scene","to":"native","stage":"committed"}' > "$TAKE"
  touch "$STATE/reapply.request"
  rmdir "$lock" 2>/dev/null || true
  return 0
}

_takeover_scene() {
  # rollback: BACKEND=scene -> stop native cycle -> release_live -> Scene deploy
  [ -f "$CFG/v242.conf" ] && sed -i 's/^BACKEND=.*/BACKEND=scene/' "$CFG/v242.conf" 2>/dev/null || true
  [ -f "$LIVE/bin/v242/manager-stop" ] && sh "$LIVE/bin/v242/manager-stop" >/dev/null 2>&1 || true
  if command -v release_live >/dev/null 2>&1; then release_live >/dev/null 2>&1 || true; fi
  echo scene > "$STATE/backend.last"
  echo "$(date '+%F %T') backend scene rollback" >> "$LOG"
  touch "$STATE/reapply.request"
  return 0
}

case "${1:-}" in
  once) _first_once ;;
  native) _takeover_native ;;
  scene) _takeover_scene ;;
  *) echo "usage: migrate.sh once|native|scene" >&2; exit 2 ;;
esac
