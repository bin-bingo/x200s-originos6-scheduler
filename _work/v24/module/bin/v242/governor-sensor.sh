#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — governor 传感器读取（§4，只读 /sys/class/thermal）。
# 用法: governor-sensor.sh -> 输出 "<soc_c> <batt_c> <sensor_ok>"
# 只读 thermal_zone*/{type,temp}，type 含 soc_max/soc_thermal/cpu_max 取 max；
# 电池 /sys/class/power_supply/battery/temp；毫度→度按整数截断。
set -u
ROOT="${HP_SYSROOT:-/}"
MAX=-273; FOUND=0
for z in "$ROOT"/sys/class/thermal/thermal_zone*; do
  [ -d "$z" ] || continue
  t=$(cat "$z/type" 2>/dev/null || true)
  case "$t" in *soc*|*cpu*) v=$(cat "$z/temp" 2>/dev/null || true); FOUND=1
      [ -n "$v" ] || continue; v=$((v/1000)); [ "$v" -gt "$MAX" ] && MAX="$v" ;;
  esac
done
BATT=$(cat "$ROOT/sys/class/power_supply/battery/temp" 2>/dev/null || echo 0); BATT=$((BATT/10))
if [ "$FOUND" = 0 ]; then echo "$MAX $BATT 0"; exit 1; fi
echo "$MAX $BATT 1"
