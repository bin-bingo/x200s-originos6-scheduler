#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — F2 温控 governor 状态机（§4 / §13.2）
# 用法（state-dir 默认 $HP_STATE_DIR 或 $LIVE/state）:
#   governor.sh sample <soc_c> <batt_c> <charging0|1> <screen0|1> <game0|1> <desired_mode> <now_epoch>
#   governor.sh status
#   governor.sh reset
# 输出: 每次 sample 后打印 effective 与 JSON 单行。
# 真机 sysfs 读取另见 governor-sensor.sh（本文件的 sample 输入供 mock/调用者传入）。
set -u

STATE_DIR="${HP_STATE_DIR:-${LIVE:-/data/adb/hp_scene_n1_live}/state}"
mkdir -p "$STATE_DIR" 2>/dev/null || true
ST="$STATE_DIR/governor.state"
JS="$STATE_DIR/governor.json"

# 阈值（§4；可由 config/governor.conf 覆盖）
GOV_SOC_L1="${GOV_SOC_L1:-78}"
GOV_SOC_L2="${GOV_SOC_L2:-85}"
GOV_SOC_L3="${GOV_SOC_L3:-100}"
GOV_BATT_L1="${GOV_BATT_L1:-41}"
GOV_BATT_CHG_L1="${GOV_BATT_CHG_L1:-46}"
GOV_BATT_CHG_L2="${GOV_BATT_CHG_L2:-50}"
GOV_HYST_C="${GOV_HYST_C:-4}"
GOV_ENTER_SAMPLES="${GOV_ENTER_SAMPLES:-3}"
GOV_EXIT_HOLD_S="${GOV_EXIT_HOLD_S:-30}"
GOV_GAME_BONUS_C="${GOV_GAME_BONUS_C:-5}"
GOV_GAME_GRACE_S="${GOV_GAME_GRACE_S:-60}"
GOV_MIN_DWELL_S="${GOV_MIN_DWELL_S:-10}"

rank_of() { case "$1" in powersave) echo 0;; balance) echo 1;; performance) echo 2;; fast) echo 3;; pedestal) echo 4;; *) echo -1;; esac; }
name_of() { case "$1" in 0) echo powersave;; 1) echo balance;; 2) echo performance;; 3) echo fast;; 4) echo pedestal;; *) echo balance;; esac; }
ceiling_for_level() { case "$1" in 0) echo pedestal;; 1) echo performance;; 2) echo balance;; 3) echo powersave;; *) echo powersave;; esac; }

# state fields (kv): enabled level since enter_count exit_since prev_level last_game sensor_fail
st_get() { [ -f "$ST" ] && sed -n "s/^$1=//p" "$ST" | head -1; }
st_set() { # rewrite state file
  printf 'enabled=%s\nlevel=%s\nsince=%s\nenter_count=%s\nexit_since=%s\nprev_level=%s\nlast_game=%s\nsensor_fail=%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" > "$ST"
}
emit_json() { # args: level name soc batt sensor ceiling desired effective since reason
  printf '{"schema":1,"enabled":true,"level":%s,"name":"%s","soc_c":%s,"batt_c":%s,"sensor":%s,"ceiling":"%s","desired":"%s","effective":"%s","since":%s,"reason":"%s"}\n' \
    "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "${10}" > "$JS"
}

cmd_sample() {
  SOC="$1"; BATT="$2"; CHG="$3"; SCREEN="$4"; GAME="$5"; DESIRED="$6"; NOW="$7"
  EN=1; LEVEL=$(st_get level); [ -n "$LEVEL" ] || LEVEL=0
  SINCE=$(st_get since); [ -n "$SINCE" ] || SINCE="$NOW"
  ENTER=$(st_get enter_count); [ -n "$ENTER" ] || ENTER=0
  EXITS=$(st_get exit_since); [ -n "$EXITS" ] || EXITS=0
  LASTG=$(st_get last_game); [ -n "$LASTG" ] || LASTG=0

  [ "$GAME" = 1 ] && LASTG="$NOW"
  BONUS=0
  if [ "$GAME" = 1 ] || [ $((NOW - LASTG)) -lt "$GOV_GAME_GRACE_S" ] && [ "$LASTG" != 0 ]; then BONUS="$GOV_GAME_BONUS_C"; fi

  # 屏幕灭: inactive 不参与（不改档，只更新显示）
  if [ "$SCREEN" = 0 ]; then
    CEIL=$(ceiling_for_level "$LEVEL"); EFF=$(minmode "$DESIRED" "$CEIL")
    emit_json "$LEVEL" "$(name_of "$LEVEL")" "$SOC" "$BATT" true "$CEIL" "$DESIRED" "$EFF" "$SINCE" screen_off
    echo "effective=$EFF level=$LEVEL"
    return 0
  fi

  # candidate: max of SoC level and battery level
  CAND=0
  [ "$SOC" -ge $((GOV_SOC_L1 + BONUS)) ] && CAND=1
  [ "$SOC" -ge $((GOV_SOC_L2 + BONUS)) ] && CAND=2
  [ "$SOC" -ge $((GOV_SOC_L3 + BONUS)) ] && CAND=3
  if [ "$CHG" = 1 ]; then
    [ "$BATT" -ge "$GOV_BATT_CHG_L1" ] && [ "$CAND" -lt 1 ] && CAND=1
    [ "$BATT" -ge "$GOV_BATT_CHG_L2" ] && [ "$CAND" -lt 2 ] && CAND=2
  else
    [ "$BATT" -ge "$GOV_BATT_L1" ] && [ "$CAND" -lt 1 ] && CAND=1
  fi

  REASON=hold
  if [ "$CAND" -gt "$LEVEL" ]; then
    ENTER=$((ENTER + 1)); EXITS=0
    if [ "$ENTER" -ge "$GOV_ENTER_SAMPLES" ]; then
      LEVEL=$CAND; SINCE=$NOW; ENTER=0; REASON="enter_candidate${CAND}"
    fi
  elif [ "$CAND" -lt "$LEVEL" ]; then
    ENTER=0
    # 温度回落到本档进入阈值-HYST 且持续 EXIT_HOLD_S；且满足最小驻留
    TRIG=$((LEVEL == 1 ? GOV_SOC_L1 : (LEVEL == 2 ? GOV_SOC_L2 : GOV_SOC_L3)))
    if [ "$SOC" -le $((TRIG - GOV_HYST_C)) ] || [ "$SOC" = 0 ]; then
      [ "$EXITS" = 0 ] && EXITS="$NOW"
      if [ $((NOW - EXITS)) -ge "$GOV_EXIT_HOLD_S" ] && [ $((NOW - SINCE)) -ge "$GOV_MIN_DWELL_S" ]; then
        LEVEL=$((LEVEL - 1)); SINCE=$NOW; EXITS=0; REASON=exit_step
      fi
    else EXITS=0; fi
  else
    ENTER=0; EXITS=0
  fi

  CEIL=$(ceiling_for_level "$LEVEL")
  EFF=$(minmode "$DESIRED" "$CEIL")
  st_set 1 "$LEVEL" "$SINCE" "$ENTER" "$EXITS" "$LEVEL" "$LASTG" 0
  emit_json "$LEVEL" "$(name_of "$LEVEL")" "$SOC" "$BATT" true "$CEIL" "$DESIRED" "$EFF" "$SINCE" "$REASON"
  echo "effective=$EFF level=$LEVEL"
}

minmode() { # min in rank order: desired cannot exceed ceiling (只降不升)
  a=$(rank_of "$1"); b=$(rank_of "$2")
  if [ "$a" -lt 0 ]; then echo "$2"; return; fi
  if [ "$a" -le "$b" ]; then echo "$1"; else echo "$2"; fi
}

cmd_status() {
  if [ -f "$JS" ]; then cat "$JS"; else echo '{"schema":1,"enabled":false,"level":0,"name":"normal","sensor":false,"ceiling":"pedestal","desired":"unknown","effective":"unknown","since":0,"reason":"never"}'; fi
}
cmd_reset() { st_set 1 0 0 0 0 0 0 0; echo '{"schema":1,"enabled":true,"level":0,"name":"normal","sensor":true,"ceiling":"pedestal","desired":"balance","effective":"balance","since":0,"reason":"reset"}'; }

case "${1:-status}" in
  sample) shift; cmd_sample "$@" ;;
  status) cmd_status ;;
  reset) cmd_reset ;;
  *) echo "usage: governor.sh sample <soc> <batt> <charging> <screen> <game> <desired> <now> | status | reset" >&2; exit 2 ;;
esac
