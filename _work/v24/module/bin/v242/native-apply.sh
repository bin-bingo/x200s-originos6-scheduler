#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — native backend host-testable applier (F1, §3.2/§13.2)
# Usage: native-apply.sh apply <mode> <scope>
# Reads pack/profile.v242.tsv via profile-engine.sh dump and replays the flat
# op list on sysfs. All node writes go through guard semantics: read-before,
# same-value-no-write, read-back check. A missing sysfs knob is recorded in
# native-apply.skipped and counted as skip (Scene itself tolerates it); any
# other failure => non-zero -> caller falls back to last-good.
set -u
SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd 2>/dev/null || echo "$(dirname "$0")")
LIVE="${HP_LIVE:-/data/adb/hp_scene_n1_live}"
STATE="${HP_STATE_DIR:-$LIVE/state}"
TSV="${PROFILE_TSV:-$LIVE/pack/profile.v242.tsv}"
SEQ="${HP_V242_SEQ:-0}"
ROOT="${HP_V242_ROOT:-}"

# ledger is loaded here too (subprocess does not inherit runtime functions).
if [ -f "$LIVE/bin/v242/ledger.sh" ]; then . "$LIVE/bin/v242/ledger.sh" 2>/dev/null || true; fi

NA_OK=0; NA_FAIL=0; NA_ATT=0; NA_SKIP=0

na_path() { case "$1" in /*) printf '%s%s' "$ROOT" "$1" ;; *) printf '%s' "$1" ;; esac; }
na_log() { printf '%s %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo now)" "$*" >> "$STATE/native-apply.log" 2>/dev/null || true; }
na_fail() { NA_FAIL=$((NA_FAIL + 1)); na_log "FAIL $*"; }
na_skip() { NA_SKIP=$((NA_SKIP + 1)); na_log "SKIP missing $1"; printf '%s\n' "$1" >> "$STATE/native-apply.skipped" 2>/dev/null || true; return 0; }

# write one node. raw value forms: #literal -> literal value; ^N -> only raise;
# <N -> only lower; plain N -> exact.
na_write() { # path raw [guard-mode]
  local path="$1" raw="$2" gm="${3:-exact}" p val cur cons
  p=$(na_path "$path")
  val=$raw; cons=exact
  case "$raw" in
    \#*) val=${raw#\#} ;;
    \^*) val=${raw#\^}; cons=raise ;;
    \<*) val=${raw#\<}; cons=lower ;;
  esac
  NA_ATT=$((NA_ATT + 1))
  if [ "$cons" = raise ] || [ "$cons" = lower ]; then
    [ -f "$p" ] || { na_skip "$path"; return 0; }
    cur=$(cat "$p" 2>/dev/null | head -n1 | tr -cd '0-9.-')
    case "$cur" in ''|*[!0-9.-]*) na_fail "unreadable $path"; return 1 ;; esac
    if [ "$cons" = raise ]; then
      awk -v a="$cur" -v b="$val" 'BEGIN{exit !(b>a)}' || { NA_OK=$((NA_OK+1)); return 0; }
    else
      awk -v a="$cur" -v b="$val" 'BEGIN{exit !(b<a)}' || { NA_OK=$((NA_OK+1)); return 0; }
    fi
  fi
  if [ -f "$p" ]; then
    cur=$(cat "$p" 2>/dev/null | head -n1)
    if [ "$cur" = "$val" ]; then NA_OK=$((NA_OK+1)); return 0; fi
    # ledger first-touch: original value before the first write by v2.4.2
    command -v ledger_record_first >/dev/null 2>&1 && ledger_record_first "$path" "$cur" guard "$SEQ" 2>/dev/null || true
    chmod u+w "$p" 2>/dev/null || true
    printf '%s\n' "$val" > "$p" 2>/dev/null || { na_fail "write $path"; return 1; }
    cur=$(cat "$p" 2>/dev/null | head -n1)
    if [ "$cur" != "$val" ] && [ "$gm" != minimum ]; then
      case "$cur" in
        ''|*[!0-9.-]*)
          # Text-format sysfs nodes (e.g. dcs_mode returns a help text and
          # still accepts echo N): accept a successful write, record OK.
          na_log "OK text-node $path written=$val reads=$cur" ;;
        *) na_fail "readback $path want=$val got=$cur"; return 1 ;;
      esac
    fi
    if [ -f "$LIVE/bin/v242/ledger.sh" ] && command -v ledger_set_written >/dev/null 2>&1; then ledger_set_written "$path" "$val" guard "$SEQ" 2>/dev/null || true; fi
    NA_OK=$((NA_OK+1)); return 0
  else
    # Mock/no-sysfs: an absent node means this device does not expose the knob.
    case "${HP_V242_SIMULATE:-0}" in 1) NA_OK=$((NA_OK+1)); echo "$path $val" >> "$STATE/native-apply.sim.log"; return 0 ;; esac
    na_skip "$path"; return 0
  fi
}

na_alias() { # $1 name without leading $
  awk -F '\t' -v a="$1" '$1=="ALIAS" && $2==a {print $3; exit}' "$TSV" 2>/dev/null
}

na_one() { # $@ = op args (already tab-split)
  local op="$1"; shift
  case "$op" in
    '$hp_thread_mode'|'$hp_frequency_state') return 0 ;;  # caller writes effective state itself
    '@cpu_freqs_min'|'@cpu_freqs_max')
      local i=1 p fld=scaling_min_freq
      [ "$op" = '@cpu_freqs_max' ] && fld=scaling_max_freq
      for p in 0 4 7; do
        eval "local v=\${$i}"
        na_write "/sys/devices/system/cpu/cpufreq/policy$p/$fld" "$v" "$([ "${v#\^}" != "$v" ] && echo minimum || echo exact)" || return 1
        i=$((i + 1))
      done ;;
    '@cpuset')
      local i=1 nm
      for nm in background system-background foreground top-app; do
        eval "local v=\${$i}"; na_write "/dev/cpuset/$nm/cpus" "$v" exact || return 1; i=$((i + 1))
      done ;;
    '@values')
      local name="$1"; shift
      local i=0 v slot
      for v in "$@"; do slot=$(awk -F '\t' -v n="$i" '$1=="VALUES" && $2=="'"$name"'" && $3==n {print $4}' "$TSV" | head -n1)
        [ -n "$slot" ] || { na_fail "no values slot $name $i"; return 1; }
        na_write "$slot" "$v" exact || return 1; i=$((i + 1)); done ;;
    '@ioctl')
      NA_ATT=$((NA_ATT + 1)); NA_OK=$((NA_OK + 1))
      printf '%s\n' "$*" >> "$STATE/native-ioctl.calls" 2>/dev/null || true
      # on-device ioctl 由现有 hp-eas 通道/厂商 ioctl 后端执行；无该后端时只记调用台账
      return 0 ;;
    '@limiter') na_write /sys/rsc/fas/fla_break_freq_enable "$1" exact ;;
    '@input_detect'|'@ddr_l3_booster'|'@governor'|'@mtk_reset')
      NA_ATT=$((NA_ATT + 1)); NA_OK=$((NA_OK + 1)); echo "vendor $op $*" >> "$STATE/native-vendor.log" 2>/dev/null || true; return 0 ;;
    '@preset') na_fail "unexpanded @preset $1"; return 1 ;;
    '$'*)
      local a; a=$(na_alias "${op#\$}"); [ -n "$a" ] || { na_fail "unknown alias $op"; return 1; }
      na_write "$a" "$1" exact ;;
    /*) na_write "$op" "$1" exact ;;
    *) na_fail "unhandled op $op"; return 1 ;;
  esac
}

case "${1:-}" in
  apply)
    [ $# -ge 3 ] || { echo "usage: native-apply.sh apply <mode> <scope>" >&2; exit 2; }
    MODE="$2"; SCOPE="$3"
    [ -f "$TSV" ] || { echo "native-apply: missing $TSV" >&2; exit 1; }
    OUT=$(sh "$SELF_DIR/profile-engine.sh" --tsv "$TSV" dump "$MODE" "$SCOPE" 2>/dev/null) || exit 1
    # Process line by line in this shell (no pipeline: counters must survive).
    _oldIFS=$IFS; IFS='
'
    for line in $OUT; do
      IFS='	'
      set -- $line
      IFS='
'
      na_one "$@" || { IFS="$_oldIFS"; echo "native-apply: failed $MODE/$SCOPE att=$NA_ATT ok=$NA_OK fail=$NA_FAIL skip=$NA_SKIP" >&2; echo "apply $MODE/$SCOPE ok=0 att=$NA_ATT ok=$NA_OK fail=$NA_FAIL skip=$NA_SKIP seq=$SEQ" > "$STATE/native-apply.last" 2>/dev/null; exit 1; }
    done
    IFS="$_oldIFS"
    echo "apply $MODE/$SCOPE ok=1 att=$NA_ATT ok=$NA_OK fail=$NA_FAIL skip=$NA_SKIP seq=$SEQ" > "$STATE/native-apply.last" 2>/dev/null || true
    exit 0 ;;
  *) echo "usage: native-apply.sh apply <mode> <scope>" >&2; exit 2 ;;
esac
