#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — ctl 新命令入口（§5/§13）→ 转 bin/v242 子脚本
# 用法: ctl.sh manage-off|manage-on|manage-status | governor-status | dev-on | selfcheck [--accept] | rules-validate <f> | dev-validate <f> | backend native|scene | safe-reset
set -u
D=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
LIVE="${HP_LIVE:-/data/adb/hp_scene_n1_live}"
case "${1:-}" in
  manage-off|manage-on|manage-status) exec sh "$D/v242/manage.sh" "$1" ;;
  governor-status) exec sh "$D/v242/governor.sh" status ;;
  dev-on) sed -i 's/^DEV_MODE=.*/DEV_MODE=1/' "$LIVE/config/v242.conf" 2>/dev/null; echo "dev-on" ;;
  selfcheck) shift; exec python3 "$D/../../tools/v242_selfcheck.py" "$@" 2>/dev/null || echo "selfcheck: python3 unavailable (host only)" ;;
  rules-validate) exec python3 "$D/../../tools/v242_rules.py" validate "$2" ;;
  dev-validate) exec python3 "$D/../../tools/v242_dev.py" validate "$2" 2>/dev/null || echo "dev-validate requires host python" ;;
  backend) exec sh "$D/v242/migrate.sh" "${2:-}" ;;
  safe-reset) exec sh "$D/v242/bootguard.sh" safe-reset ;;
  *) echo "ctl.sh: unknown command: ${1:-}" >&2; exit 2 ;;
esac
