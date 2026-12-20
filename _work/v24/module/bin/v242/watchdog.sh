#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — §13.4 launch.sh watchdog (controller heartbeat)
# heartbeat file mtime older than 15s OR pid missing => restart controller at most
# twice; the third failure => state/safe_mode.flag + BACKEND=scene.
set -u
LIVE="${HP_LIVE:-/data/adb/hp_scene_n1_live}"
STATE="$LIVE/state"
COUNT="$STATE/controller.restart.count"
while :; do
  sleep 5 2>/dev/null || sleep 5
  [ -f "$STATE/stopping" ] && exit 0
  now=$(date +%s 2>/dev/null || echo 0)
  hb=$(stat -c %Y "$STATE/controller.heartbeat" 2>/dev/null || echo 0)
  pid=$(cat "$STATE/supervisor.pid" 2>/dev/null | tr -cd '0-9')
  alive=0
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
  stale=0
  [ "$hb" -gt 0 ] || stale=1
  [ $((now - hb)) -gt 15 ] && stale=1
  [ "$alive" = 1 ] && [ "$stale" = 0 ] && continue
  c=$(cat "$COUNT" 2>/dev/null | tr -cd '0-9'); [ -n "$c" ] || c=0; c=$((c + 1)); echo "$c" > "$COUNT"
  echo "$(date '+%F %T') watchdog: controller alive=$alive hb_age=$((now - hb)) restart=$c" >> "$STATE/watchdog.log"
  if [ "$c" -ge 3 ]; then
    echo SAFE_MODE > "$STATE/safe_mode.flag"
    [ -f "$LIVE/config/v242.conf" ] && sed -i 's/^BACKEND=.*/BACKEND=scene/' "$LIVE/config/v242.conf" 2>/dev/null || true
    exit 0
  fi
  [ "$alive" = 1 ] && kill -TERM "$pid" 2>/dev/null || true
  sleep 1
  ( /system/bin/sh "$LIVE/bin/controller.sh" start >/dev/null 2>&1 & ) || true
done
