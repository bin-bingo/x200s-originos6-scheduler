#!/system/bin/sh
# X200s v2.4.1 read-only snapshot assembler.  It is normally invoked through
# webapi.sh; the stream loop sources this file with HP_STATE_SNAPSHOT_SOURCED=1
# to reuse the same collector without starting another shell.
[ -n "${PATH##*/data/adb/ksu/bin*}" ] && PATH="/data/adb/ksu/bin:/data/adb/magisk:/data/adb/ap/bin:/system/bin:/system/xbin:/vendor/bin:$PATH"
export PATH
LIVE="${LIVE:-/data/adb/hp_scene_n1_live}"

if [ "${HP_STATE_SNAPSHOT_SOURCED:-0}" != 1 ]; then
  if [ ! -r "$LIVE/common.sh" ]; then
    printf '%s\n' '{"ok":false,"error":"快照后端不可用","code":"E_BACKEND"}'
    exit 1
  fi
  . "$LIVE/common.sh"
fi
: "${STATE:=$LIVE/state}"

snap_mono_ms() {
  local up sec frac
  read -r up _ < /proc/uptime 2>/dev/null || return 1
  case "$up" in *.*) ;; *) return 1 ;; esac
  sec=${up%%.*}
  frac=${up#*.}
  case "$sec" in ''|*[!0-9]*) return 1 ;; esac
  case "$frac" in ''|*[!0-9]*) return 1 ;; esac
  frac="${frac}000"
  frac=${frac%"${frac#???}"}
  case "$frac" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' $(( sec * 1000 + 1$frac - 1000 ))
}

snap_wall_ms() {
  local ms
  ms=$(hp_now_ms 2>/dev/null | head -n 1 | tr -cd '0-9')
  [ -n "$ms" ] || return 1
  printf '%s\n' "$ms"
}

snap_read_rev() {
  local r
  r=$(head -n 1 "$STATE/webapi.rev" 2>/dev/null | tr -d ' \t\r\n')
  case "$r" in
    ''|*[!0-9]*) r=0 ;;
  esac
  r=${r#"${r%%[!0]*}"}
  [ -n "$r" ] || r=0
  printf '%s\n' "$r"
}

# Remove JSON whitespace outside strings while preserving every byte inside
# strings (including UTF-8 text and escaped quotes).  Output is one line.
snap_compact_json() {
  LC_ALL=C awk '
    BEGIN { instr = 0; esc = 0 }
    {
      n = length($0)
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1)
        if (instr) {
          out = out c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") instr = 0
        } else if (c == "\"") {
          instr = 1
          out = out c
        } else if (c == " " || c == "\t" || c == "\r" || c == "\n") {
          # JSON whitespace outside a string is insignificant.
        } else {
          out = out c
        }
      }
    }
    END { printf "%s\n", out }
  '
}

# Reject truncated or otherwise malformed metadata before it can reach the
# WebUI as a `modes` frame.  A small recursive-descent parser is used instead
# of jq because supported Android images do not reliably ship a JSON tool.
snap_json_valid() {
  printf '%s' "$1" | LC_ALL=C awk '
    function skipws(   c) {
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == " " || c == "\t" || c == "\r" || c == "\n") i++
        else break
      }
    }
    function pstring(   c, e) {
      if (substr(s, i, 1) != "\"") { ok = 0; return }
      i++
      while (i <= n) {
        c = substr(s, i, 1); i++
        if (c == "\"") return
        if (c == "\\") {
          if (i > n) { ok = 0; return }
          e = substr(s, i, 1); i++
          if (index("\"\\/bfnrtu", e) == 0) { ok = 0; return }
          if (e == "u") {
            if (substr(s, i, 4) !~ /^[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]$/) { ok = 0; return }
            i += 4
          }
        }
      }
      ok = 0
    }
    function pnumber(   start, tok) {
      start = i
      while (i <= n && substr(s, i, 1) ~ /[-+0-9.eE]/) i++
      tok = substr(s, start, i - start)
      if (tok !~ /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$/) ok = 0
    }
    function pvalue(   c) {
      skipws()
      if (!ok) return
      c = substr(s, i, 1)
      if (c == "\"") { pstring(); return }
      if (c == "{") { pobject(); return }
      if (c == "[") { parray(); return }
      if (substr(s, i, 4) == "true") { i += 4; return }
      if (substr(s, i, 4) == "null") { i += 4; return }
      if (substr(s, i, 5) == "false") { i += 5; return }
      pnumber()
    }
    function pobject(   c) {
      i++
      skipws()
      if (substr(s, i, 1) == "}") { i++; return }
      while (ok) {
        skipws()
        if (substr(s, i, 1) != "\"") { ok = 0; return }
        pstring()
        if (!ok) return
        skipws()
        if (substr(s, i, 1) != ":") { ok = 0; return }
        i++
        pvalue()
        if (!ok) return
        skipws()
        c = substr(s, i, 1)
        if (c == ",") { i++; continue }
        if (c == "}") { i++; return }
        ok = 0; return
      }
    }
    function parray(   c) {
      i++
      skipws()
      if (substr(s, i, 1) == "]") { i++; return }
      while (ok) {
        pvalue()
        if (!ok) return
        skipws()
        c = substr(s, i, 1)
        if (c == ",") { i++; continue }
        if (c == "]") { i++; return }
        ok = 0; return
      }
    }
    { s = s $0 }
    END {
      n = length(s); i = 1; ok = 1
      skipws()
      if (substr(s, i, 1) != "{") ok = 0
      if (ok) { pobject(); skipws() }
      if (i <= n) ok = 0
      exit (ok ? 0 : 1)
    }
  '
}

snap_sha256_hex() {
  local hex bb
  if command -v sha256sum >/dev/null 2>&1; then
    hex=$(sha256sum 2>/dev/null | awk '{print $1; exit}')
  else
    bb=$(hp_busybox 2>/dev/null) || return 1
    [ -n "$bb" ] || return 1
    hex=$("$bb" sha256sum 2>/dev/null | awk '{print $1; exit}')
  fi
  [ -n "$hex" ] || return 1
  case "$hex" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#hex}" -eq 64 ] || return 1
  printf '%s\n' "$hex"
}

# Load and compact the same metadata source used by metrics.sh modes.  Sets
# SNAP_MODES_OK (0|1), SNAP_MODES_JSON and SNAP_MODES_DIGEST.  Failure is not
# fatal to a snapshot: both modes fields simply become null.
snap_read_modes() {
  local raw compact hex
  SNAP_MODES_OK=0
  SNAP_MODES_JSON=""
  SNAP_MODES_DIGEST=""
  raw=$(/system/bin/sh "$LIVE/bin/metrics.sh" modes 2>/dev/null) || return 1
  [ -n "$raw" ] || return 1
  compact=$(printf '%s' "$raw" | snap_compact_json 2>/dev/null) || return 1
  [ -n "$compact" ] || return 1
  case "$compact" in "{"*) ;; *) return 1 ;; esac
  snap_json_valid "$compact" || return 1
  hex=$(printf '%s' "$compact" | snap_sha256_hex 2>/dev/null) || return 1
  [ -n "$hex" ] || return 1
  SNAP_MODES_OK=1
  SNAP_MODES_JSON=$compact
  SNAP_MODES_DIGEST="sha256:$hex"
  return 0
}

snap_read_metrics() {
  local out
  out=$(/system/bin/sh "$LIVE/bin/metrics.sh" snapshot-fields 2>/dev/null) || return 1
  [ -n "$out" ] || return 1
  case "$out" in
    *'"ok":false'*) return 1 ;;
    '"metrics":{'*',"recorder":'*) ;;
    *) return 1 ;;
  esac
  SNAP_FIELDS=$out
  return 0
}

# v2.4.2 read-only observability fields (§8 / §13.2): governor / decision / dev.
# Pure reads of state files, never writes; missing files degrade to null.
snap_read_v242_fields() {
  local gj="$STATE/governor.json" dj="$STATE/decision.json"
  local ge gl gc gs gb gr de ee se be dt mf
  SNAP_V242_FIELDS=""
  if [ -s "$gj" ]; then
    ge=$(sed -n 's/.*"enabled"[[:space:]]*:[[:space:]]*\(true\|false\).*/\1/p' "$gj" 2>/dev/null | head -n1)
    gl=$(sed -n 's/.*"level"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$gj" 2>/dev/null | head -n1)
    gc=$(sed -n 's/.*"ceiling"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$gj" 2>/dev/null | head -n1)
    gs=$(sed -n 's/.*"soc_c"[[:space:]]*:[[:space:]]*\(-\{0,1\}[0-9][0-9]*\).*/\1/p' "$gj" 2>/dev/null | head -n1)
    gb=$(sed -n 's/.*"batt_c"[[:space:]]*:[[:space:]]*\(-\{0,1\}[0-9][0-9]*\).*/\1/p' "$gj" 2>/dev/null | head -n1)
    gr=$(sed -n 's/.*"reason"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$gj" 2>/dev/null | head -n1)
    SNAP_V242_FIELDS="$SNAP_V242_FIELDS,\"governor\":{\"enabled\":${ge:-false},\"level\":${gl:-0},\"ceiling\":\"${gc:-pedestal}\",\"soc_c\":${gs:-0},\"batt_c\":${gb:-0},\"reason\":\"${gr:-}\"}"
  else
    SNAP_V242_FIELDS="$SNAP_V242_FIELDS,\"governor\":null"
  fi
  if [ -s "$dj" ]; then
    de=$(sed -n 's/.*"desired"[[:space:]]*:[[:space:]]*{[^}]*"mode"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$dj" 2>/dev/null | head -n1)
    ee=$(sed -n 's/.*"effective"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$dj" 2>/dev/null | head -n1)
    se=$(sed -n 's/.*"source"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$dj" 2>/dev/null | head -n1)
    be=$(sed -n 's/.*"backend"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$dj" 2>/dev/null | head -n1)
    SNAP_V242_FIELDS="$SNAP_V242_FIELDS,\"decision\":{\"desired\":\"${de:-}\",\"effective\":\"${ee:-}\",\"source\":\"${se:-}\",\"backend\":\"${be:-}\"}"
  else
    SNAP_V242_FIELDS="$SNAP_V242_FIELDS,\"decision\":null"
  fi
  if [ -f "$STATE/dev-trial.json" ]; then dt=true; else dt=false; fi
  SNAP_V242_FIELDS="$SNAP_V242_FIELDS,\"dev\":{\"enabled\":$(grep -q '^[[:space:]]*DEV_MODE[[:space:]]*=[[:space:]]*1' "$LIVE/config/v242.conf" 2>/dev/null && echo true || echo false),\"trial\":$dt}"
  mf=$(cat "$LIVE/config/managed.flag" 2>/dev/null | tr -cd '0-9' | head -c 1)
  [ "$mf" = 0 ] || mf=1
  SNAP_V242_FIELDS="$SNAP_V242_FIELDS,\"managedFlag\":$mf"
  return 0
}

# Build one coherent snapshot and set SNAP_OUT_JSON plus component globals:
# SNAP_REV, SNAP_GENERATED_AT_MS, SNAP_UPTIME_MS, SNAP_MODES_OK/JSON/DIGEST,
# SNAP_FIELDS.  Return 0 success, 3 if a write lock is present (E_BUSY), 1 on
# backend failure.  The rev is sampled before and after collection; an active
# writer is never waited for.  Up to three retries are allowed when rev moved
# without a lock remaining visible.
snap_collect() {
  local rev_before rev_after retries wall mono modes_blob
  SNAP_COLLECT_RC=1
  SNAP_ERROR_CODE=E_BACKEND
  SNAP_OUT_JSON=""
  SNAP_FIELDS=""
  SNAP_V242_FIELDS=""
  SNAP_MODES_OK=0
  SNAP_MODES_JSON=""
  SNAP_MODES_DIGEST=""
  SNAP_REV=0
  SNAP_GENERATED_AT_MS=0
  SNAP_UPTIME_MS=0
  if [ -e "$STATE/webapi.lock" ]; then
    SNAP_COLLECT_RC=3
    SNAP_ERROR_CODE=E_BUSY
    return 3
  fi
  retries=0
  while :; do
    if [ -e "$STATE/webapi.lock" ]; then
      SNAP_COLLECT_RC=3
      SNAP_ERROR_CODE=E_BUSY
      return 3
    fi
    rev_before=$(snap_read_rev 2>/dev/null)
    case "$rev_before" in
      ''|*[!0-9]*) return 1 ;;
    esac
    SNAP_REV=$rev_before
    snap_read_modes 2>/dev/null || :
    if ! snap_read_metrics; then
      if [ -e "$STATE/webapi.lock" ]; then
        SNAP_COLLECT_RC=3
        SNAP_ERROR_CODE=E_BUSY
        return 3
      fi
      SNAP_COLLECT_RC=1
      SNAP_ERROR_CODE=E_BACKEND
      return 1
    fi
    if [ -e "$STATE/webapi.lock" ]; then
      SNAP_COLLECT_RC=3
      SNAP_ERROR_CODE=E_BUSY
      return 3
    fi
    rev_after=$(snap_read_rev 2>/dev/null)
    if [ "$rev_after" != "$rev_before" ]; then
      if [ "$retries" -ge 3 ]; then
        SNAP_COLLECT_RC=1
        SNAP_ERROR_CODE=E_BACKEND
        return 1
      fi
      retries=$((retries + 1))
      continue
    fi
    wall=$(snap_wall_ms 2>/dev/null) || return 1
    mono=$(snap_mono_ms 2>/dev/null) || return 1
    if [ "$SNAP_MODES_OK" = 1 ]; then
      modes_blob="\"modesDigest\":\"$SNAP_MODES_DIGEST\",\"modes\":$SNAP_MODES_JSON"
    else
      modes_blob='"modesDigest":null,"modes":null'
    fi
    SNAP_GENERATED_AT_MS=$wall
    SNAP_UPTIME_MS=$mono
    snap_read_v242_fields 2>/dev/null || :
    SNAP_OUT_JSON="{\"ok\":true,\"version\":\"v2.4.2\",\"v\":1,\"rev\":$rev_before,\"generatedAtMs\":$wall,\"uptimeMs\":$mono,$modes_blob,$SNAP_FIELDS$SNAP_V242_FIELDS}"
    SNAP_COLLECT_RC=0
    SNAP_ERROR_CODE=""
    return 0
  done
}

snap_cli_snapshot() {
  local rc
  if [ "$#" -ne 0 ]; then
    printf '%s\n' '{"ok":false,"error":"用法：state-snapshot.sh snapshot","code":"E_USAGE"}'
    return 2
  fi
  snap_collect
  rc=$?
  case "$rc" in
    0)
      printf '%s\n' "$SNAP_OUT_JSON"
      return 0
      ;;
    3)
      printf '%s\n' '{"ok":false,"error":"写操作进行中，请稍后重试","code":"E_BUSY"}'
      return 3
      ;;
    *)
      printf '%s\n' '{"ok":false,"error":"快照后端暂不可用","code":"E_BACKEND"}'
      return 1
      ;;
  esac
}

if [ "${HP_STATE_SNAPSHOT_SOURCED:-0}" != 1 ]; then
  case "${1:-}" in
    snapshot)
      shift || :
      snap_cli_snapshot "$@"
      exit $?
      ;;
    *)
      printf '%s\n' '{"ok":false,"error":"用法：state-snapshot.sh snapshot","code":"E_USAGE"}'
      exit 2
      ;;
  esac
fi
