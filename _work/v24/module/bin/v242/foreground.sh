#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — 自采前台（§3.3）：只读 dumpsys，不读 Scene 任何文件。
# 用法: foreground.sh once      # 采一次，打印 pkg|activity 或 unknown
#       foreground.sh watch 1   # 每 1 秒采；防抖连续 2 次一致→state/fg.json
set -u
STATE_DIR="${HP_STATE_DIR:-${LIVE:-/data/adb/hp_scene_n1_live}/state}"
FGJSON="$STATE_DIR/fg.json"

fg_probe_once() {
  # 主：dumpsys activity activities 的 mResumedActivity（只取 top resumed activity）
  line=$(dumpsys activity activities 2>/dev/null | grep -m1 -E 'mResumedActivity' | head -1)
  comp=$(printf '%s' "$line" | sed -n 's/.* \([A-Za-z0-9_.]*\/[A-Za-z0-9_.$]*\).*/\1/p' | head -1)
  [ -n "$comp" ] || {
    line=$(dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus' | head -1)
    comp=$(printf '%s' "$line" | sed -n 's/.* \([A-Za-z0-9_.]*\/[A-Za-z0-9_.$]*\).*/\1/p' | head -1)
  }
  [ -n "$comp" ] || { echo "unknown|unknown"; return 1; }
  echo "${comp%%/*}|${comp#*/}"
}

write_fg() { # pkg activity since confidence
  printf '{"package":"%s","activity":"%s","since":%s,"confidence":%s}\n' "$1" "$2" "$3" "$4" > "$FGJSON"
}

case "${1:-once}" in
 once) fg_probe_once ;;
 watch)
   prev=""; same=0; since=0
   while true; do
     cur=$(fg_probe_once || true); now=$(date +%s)
     if [ "$cur" = "$prev" ]; then same=$((same+1)); else same=1; prev=$cur; since=$now; fi
     if [ "$same" -ge 2 ] && [ "$cur" != "unknown|unknown" ]; then
       write_fg "${cur%%|*}" "${cur#*|}" "$since" "$same"
     elif [ "$same" -ge 3 ] && [ "$cur" = "unknown|unknown" ]; then
       printf 'FG_UNKNOWN\n' > "$STATE_DIR/fg.unknown"
     fi
     sleep "${2:-1}"
   done ;;
 *) echo "usage: foreground.sh once | watch [sec]" >&2; exit 2 ;;
esac
