#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — boot guard（§13.4）
# state/boot.json: {boot_count,healthy}; service 启动前 +1 再起 controller；
# controller 首次 apply 成功并稳定 30s 后 healthy=1 count=0（不等 boot-completed）；
# 上一轮没 healthy 累计≥3 → state/safe_mode.flag（BACKEND=scene / 无 Scene managed.flag=0+release_live）。
set -u
LIVE="${LIVE:-/data/adb/hp_scene_n1_live}"
STATE_DIR="${HP_STATE_DIR:-${LIVE}/state}"
B="$STATE_DIR/boot.json"; SAFE="$STATE_DIR/safe_mode.flag"
read_state() { [ -f "$B" ] && cat "$B" || echo '{"boot_count":0,"healthy":1}'; }
write_state() { printf '{"boot_count":%s,"healthy":%s}\n' "$1" "$2" > "$B"; }

case "${1:-status}" in
  begin) # service 启动前调用
    s=$(read_state); c=$(echo "$s" | sed -n 's/.*"boot_count":\([0-9]*\).*/\1/p'); c=${c:-0}; c=$((c+1))
    if [ -f "$B" ] && echo "$s" | grep -q '"healthy":0'; then
      if [ "$c" -ge 3 ]; then
        echo "SAFE_MODE" > "$SAFE"
        echo "SAFE_MODE boot_count=$c" >> "$STATE_DIR/safe_mode.log" 2>/dev/null || true
        if [ -f "$LIVE/config/v242.conf" ]; then
          sed -i 's/^BACKEND=.*/BACKEND=scene/' "$LIVE/config/v242.conf" 2>/dev/null || true
        fi
      fi
    fi
    write_state "$c" 0; echo "boot_count=$c healthy=0" ;;
  healthy) write_state 0 1; rm -f "$STATE_DIR/boot.stable-since"; echo "healthy=1 boot_count=0" ;;
  status) read_state ;;
  safe-reset)
    rm -f "$SAFE" "$STATE_DIR/boot.stable-since"
    echo '{"boot_count":0,"healthy":1}' > "$B"
    echo "safe reset" ;;
  *) echo "usage: bootguard.sh begin|healthy|status|safe-reset" >&2; exit 2 ;;
esac
