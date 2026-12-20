#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — decision chain integration runtime (§3.1/§4/§13.2/§13.3)
# Sourced from common.sh AFTER hardware.sh / thread-control.sh are available.
# Semantics:
#   decision_select -> governor cap -> native backend apply -> decision.json
#   all state writers hold $STATE/control.lock and re-check state/control.seq.
# Every function degrades to no-op when its config/data file is absent.

V242_RUNTIME_LOADED=1

v242_conf_get() { # $1=key $2=default
  local __k="$1" __d="${2:-}" __v=""
  if [ -f "$LIVE/config/v242.conf" ] && [ ! -L "$LIVE/config/v242.conf" ]; then
    __v=$(sed -n "s/^[[:space:]]*$__k[[:space:]]*=[[:space:]]*//p" "$LIVE/config/v242.conf" 2>/dev/null | tail -n 1 | tr -d '\r')
  fi
  [ -n "$__v" ] || __v="$__d"
  printf '%s' "$__v"
}

v242_hwcap_ok() {
  [ -f "$STATE/hwcap.json" ] || return 0
  grep -q '"ok"[[:space:]]*:[[:space:]]*false' "$STATE/hwcap.json" 2>/dev/null && return 1
  return 0
}

v242_gov_enabled() {
  [ "$(v242_conf_get GOV_ENABLE 0)" = 1 ] || return 1
  v242_hwcap_ok || return 1
  return 0
}

v242_backend_native() {
  [ "$(v242_conf_get BACKEND native)" = native ] || return 1
  [ -f "$LIVE/pack/profile.v242.tsv" ] || return 1
  return 0
}

# The retry guard for guard_tick: only the native decision path owns the tick.
v242_should_handle() {
  v242_backend_native || return 1
  [ "$(v242_conf_get MANAGED 1)" != 0 ] || return 1
  [ ! -f "$STATE/safe_mode.flag" ] || return 1
  [ "$(cat "$LIVE/config/managed.flag" 2>/dev/null || echo 1)" != 0 ] || return 1
  [ "$(cat "$STATE/managed" 2>/dev/null)" != exiting ] || return 1
  return 0
}

v242_rank() {
  case "$1" in
    powersave) echo 0 ;; balance) echo 1 ;; performance) echo 2 ;; fast) echo 3 ;; pedestal) echo 4 ;; *) echo 99 ;;
  esac
}
v242_ceiling_for_level() {
  case "$1" in 0) echo pedestal ;; 1) echo performance ;; 2) echo balance ;; 3) echo powersave ;; *) echo powersave ;; esac
}
v242_minmode() { # desired ceiling -> 只降不升
  local a b
  a=$(v242_rank "$1"); b=$(v242_rank "$2")
  [ "$a" = 99 ] && { echo "$2"; return; }
  if [ "$a" -le "$b" ]; then echo "$1"; else echo "$2"; fi
}

# ---- control lock / sequence (§13.3): flock -w 2 preferred; mkdir fallback ----
V242_LOCK_HELD=0
v242_control_lock_acquire() { # returns 1 if busy after ~2s
  local i=0 ofile="$STATE/control.lock/owner" opid
  # flock -w 2 would be used where the toybox/busybox build provides it; the
  # portable path is the mkdir lock below (same lock name, same critical section).
  while [ "$i" -lt 20 ]; do
    if mkdir "$STATE/control.lock" 2>/dev/null; then
      printf '%s\n' "$$" > "$ofile" 2>/dev/null || true
      V242_LOCK_HELD=1
      return 0
    fi
    if [ -f "$ofile" ]; then
      opid=$(cat "$ofile" 2>/dev/null | tr -cd '0-9')
      [ -n "$opid" ] && ! kill -0 "$opid" 2>/dev/null && rm -rf "$STATE/control.lock" 2>/dev/null && continue
    fi
    sleep 0.1 2>/dev/null || sleep 1 2>/dev/null || true
    i=$((i + 1))
  done
  return 1
}
v242_control_lock_release() {
  if [ "$V242_LOCK_HELD" = 1 ]; then
    [ "$(cat "$STATE/control.lock/owner" 2>/dev/null | tr -cd '0-9')" = "$$" ] && rm -rf "$STATE/control.lock" 2>/dev/null || true
    V242_LOCK_HELD=0
  fi
}
v242_seq_next() { # echo next monotonic seq; only inside control.lock
  local cur=0 next
  cur=$(cat "$STATE/control.seq" 2>/dev/null | tr -cd '0-9')
  [ -n "$cur" ] || cur=0
  next=$((cur + 1))
  printf '%s\n' "$next" > "$STATE/.control.seq.$$" && mv -f "$STATE/.control.seq.$$" "$STATE/control.seq" 2>/dev/null || true
  printf '%s' "$next"
}
v242_seq_get() { cat "$STATE/control.seq" 2>/dev/null | tr -cd '0-9'; }

# ---- tiny JSON field readers for files we own (flat stable schema) ----
v242_json_str_field() { # file key
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$1" 2>/dev/null | head -n 1
}
v242_json_num_field() { # file key
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p" "$1" 2>/dev/null | head -n 1
}

v242_fg_pkg() {
  local v=""
  v=$(v242_json_str_field "$STATE/fg.json" package)
  [ -n "$v" ] || v=$(head -n 1 "$STATE/foreground.package" 2>/dev/null)
  printf '%s' "$v"
}
v242_fg_activity() {
  local v=""
  v=$(v242_json_str_field "$STATE/fg.json" activity)
  [ -n "$v" ] || v=$(head -n 1 "$STATE/foreground.component" 2>/dev/null)
  printf '%s' "$v"
}
v242_screen_on() { # echo 1|0
  if [ -n "${V242_TEST_SCREEN:-}" ]; then [ "$V242_TEST_SCREEN" = 1 ] && echo 1 || echo 0; return; fi
  if command -v hp_screen_off >/dev/null 2>&1; then hp_screen_off >/dev/null 2>&1 && echo 0 || echo 1; else echo 1; fi
}
v242_charging() {
  if [ -n "${V242_TEST_CHARGING:-}" ]; then echo "$V242_TEST_CHARGING"; return; fi
  case "$(cat /sys/class/power_supply/battery/status 2>/dev/null)" in *Charging*) echo 1 ;; *) echo 0 ;; esac
}

# ---- F4: user rule lookup — pure POSIX sh/awk (Android has no python3) ----
v242_rule_lookup() { # $1 pkg $2 activity -> sets V242_RULE_ID / V242_RULE_MODE
  V242_RULE_ID=""; V242_RULE_MODE=""
  local f="$LIVE/config/user-rules.json" out rid rmode
  [ -f "$f" ] || return 1
  out=$(awk -v pkg="$1" -v act="${2:-}" '
    function jstr(s, key,   pat, i, c, out) {
      pat = "\"" key "\"[ \t]*:"
      if (!match(s, pat)) return ""
      i = RSTART + RLENGTH
      while (i <= length(s) && substr(s, i, 1) ~ /[ \t]/) i++
      if (substr(s, i, 1) != "\"") return ""
      i++; out = ""
      while (i <= length(s)) {
        c = substr(s, i, 1)
        if (c == "\\") { i++; c = substr(s, i, 1); out = out c }
        else if (c == "\"") break
        else out = out c
        i++
      }
      return out
    }
    function jnum(s, key,   pat, t) {
      pat = "\"" key "\"[ \t]*:[ \t]*[0-9]+"
      if (!match(s, pat)) return 0
      t = substr(s, RSTART, RLENGTH); sub(/^[^:]*:[ \t]*/, "", t); return t + 0
    }
    function jbool(s, key,   pat, i) {
      pat = "\"" key "\"[ \t]*:"
      if (!match(s, pat)) return 1
      i = RSTART + RLENGTH
      while (i <= length(s) && substr(s, i, 1) ~ /[ \t]/) i++
      return (substr(s, i, 4) == "true") ? 1 : 0
    }
    { buf = buf $0 }
    END {
      s = buf
      if (!match(s, "\"rules\"[ \t]*:")) exit 1
      i = RSTART + RLENGTH
      while (i <= length(s) && substr(s, i, 1) != "[") i++
      depth = 0; instr = 0; esc = 0; start = 0; n = 0
      for (j = i + 1; j <= length(s); j++) {
        c = substr(s, j, 1)
        if (instr) { if (esc) esc = 0; else if (c == "\\") esc = 1; else if (c == "\"") instr = 0; continue }
        if (c == "\"") { instr = 1; continue }
        if (c == "{") { if (depth == 0) start = j; depth++; continue }
        if (c == "}") { depth--; if (depth == 0) { n++; rule[n] = substr(s, start, j - start + 1) } continue }
        if (c == "]" && depth == 0) break
      }
      best = 0; bestpri = -1
      for (k = 1; k <= n; k++) {
        r = rule[k]
        if (!jbool(r, "enabled")) continue
        if (jstr(r, "package") != pkg) continue
        a = jstr(r, "activity")
        if (a != "" && a != "*" && a != act) continue
        pr = jnum(r, "priority")
        if (pr > bestpri) { bestpri = pr; best = k }
      }
      if (best == 0) exit 1
      print jstr(rule[best], "id")
      print jstr(rule[best], "mode")
    }
  ' "$f" 2>/dev/null) || return 1
  rid=$(printf '%s\n' "$out" | sed -n '1p')
  rmode=$(printf '%s\n' "$out" | sed -n '2p')
  case "$rmode" in powersave|balance|performance|fast|pedestal) ;; *) return 1 ;; esac
  [ -n "$rid" ] || return 1
  V242_RULE_ID=$rid; V242_RULE_MODE=$rmode
  return 0
}

# Built-in app/game table file: $LIVE/config/app-rules.tsv (pkg<TAB>mode<TAB>app|game; optional)
v242_builtin_lookup() {
  local f="$LIVE/config/app-rules.tsv" p="$1" line m s
  [ -f "$f" ] || return 1
  line=$(awk -F '\t' -v p="$p" '$1==p {print; exit}' "$f" 2>/dev/null)
  [ -n "$line" ] || return 1
  m=$(printf '%s' "$line" | cut -f2); s=$(printf '%s' "$line" | cut -f3)
  case "$m" in powersave|balance|performance|fast|pedestal) V242_BUILTIN_MODE=$m ;; *) return 1 ;; esac
  case "$s" in game) V242_BUILTIN_SCOPE=game ;; *) V242_BUILTIN_SCOPE=app ;; esac
  return 0
}

# ---- decision_select() (§3.1, priority camera > user rule > builtin > global) ----
v242_select_desired() {
  local pkg act screen gm
  V242_SEL_MODE=""; V242_SEL_SCOPE=app; V242_SEL_SOURCE=global; V242_SEL_RULE=""
  pkg=$(v242_fg_pkg); act=$(v242_fg_activity); screen=$(v242_screen_on)
  gm=$(cat "$STATE/global-mode" 2>/dev/null); [ -n "$gm" ] || gm=$(cat "$STATE/current-mode" 2>/dev/null)
  [ -n "$gm" ] || { command -v hp_get_mode >/dev/null 2>&1 && gm=$(hp_get_mode 2>/dev/null); }
  case "$gm" in powersave|balance|performance|fast|pedestal) ;; *) gm=balance ;; esac
  V242_SEL_FG_PKG=$pkg; V242_SEL_FG_ACT=$act; V242_SEL_SCREEN=$screen

  if [ "$screen" = 0 ]; then
    V242_SEL_MODE=$gm; V242_SEL_SCOPE=inactive; V242_SEL_SOURCE=global; return 0
  fi
  if command -v hp_camera_lease_active >/dev/null 2>&1 && hp_camera_lease_active 2>/dev/null; then
    V242_SEL_MODE="camera:boost"; V242_SEL_SCOPE=app; V242_SEL_SOURCE=camera; return 0
  fi
  if [ -n "$pkg" ] && v242_rule_lookup "$pkg" "$act"; then
    V242_SEL_MODE=$V242_RULE_MODE; V242_SEL_SCOPE=app; V242_SEL_SOURCE="rule:$V242_RULE_ID"; V242_SEL_RULE=$V242_RULE_ID; return 0
  fi
  if [ -n "$pkg" ] && v242_builtin_lookup "$pkg"; then
    V242_SEL_MODE=$V242_BUILTIN_MODE; V242_SEL_SCOPE=$V242_BUILTIN_SCOPE; V242_SEL_SOURCE=$V242_BUILTIN_SCOPE; return 0
  fi
  V242_SEL_MODE=$gm; V242_SEL_SCOPE=app; V242_SEL_SOURCE=global
  [ -n "$pkg" ] && V242_SEL_SOURCE=app
  return 0
}

# ---- F2 governor integration (§4): sample -> state/governor.json ----
# Sets V242_GOV_LEVEL, V242_GOV_CEILING, V242_GOV_EFFECTIVE, V242_GOV_SENSOR
v242_governor_step() { # $1 desired $2 screen $3 game  (epoch now from caller env V242_NOW)
  local desired="$1" screen="${2:-1}" game="${3:-0}" now="${V242_NOW:-$(date +%s)}" out eff lev ceil soc batt ok cnt
  V242_GOV_LEVEL=0; V242_GOV_CEILING=pedestal; V242_GOV_EFFECTIVE="$desired"; V242_GOV_SENSOR=0
  if ! v242_gov_enabled; then
    printf '{"schema":1,"enabled":false,"level":0,"name":"normal","soc_c":0,"batt_c":0,"sensor":false,"ceiling":"pedestal","desired":"%s","effective":"%s","since":0,"reason":"disabled"}\n' "$desired" "$desired" > "$STATE/governor.json.tmp" 2>/dev/null && mv -f "$STATE/governor.json.tmp" "$STATE/governor.json" 2>/dev/null
    return 0
  fi
  out=$(sh "$LIVE/bin/v242/governor-sensor.sh" 2>/dev/null); ok=$?
  soc=$(printf '%s' "$out" | awk '{print $1}'); batt=$(printf '%s' "$out" | awk '{print $2}')
  case "$soc" in ''|*[!0-9-]*) soc=0 ;; esac; case "$batt" in ''|*[!0-9-]*) batt=0 ;; esac
  if [ "$ok" != 0 ]; then
    cnt=$(cat "$STATE/governor.sensorfail" 2>/dev/null | tr -cd '0-9'); [ -n "$cnt" ] || cnt=0; cnt=$((cnt + 1)); echo "$cnt" > "$STATE/governor.sensorfail"
    if [ "$cnt" -ge 3 ]; then
      V242_GOV_LEVEL=2; V242_GOV_CEILING=balance; V242_GOV_SENSOR=0; V242_GOV_EFFECTIVE=$(v242_minmode "$desired" balance)
      printf '{"schema":1,"enabled":true,"level":2,"name":"balance","soc_c":%s,"batt_c":%s,"sensor":false,"ceiling":"balance","desired":"%s","effective":"%s","since":%s,"reason":"sensor_fail_safe"}\n' "$soc" "$batt" "$desired" "$V242_GOV_EFFECTIVE" "$now" > "$STATE/governor.json.tmp" && mv -f "$STATE/governor.json.tmp" "$STATE/governor.json"
    fi
    return 0
  fi
  echo 0 > "$STATE/governor.sensorfail" 2>/dev/null
  out=$(sh "$LIVE/bin/v242/governor.sh" sample "$soc" "$batt" "$(v242_charging)" "$screen" "$game" "$desired" "$now" 2>/dev/null) || { :; }
  eff=$(printf '%s\n' "$out" | sed -n 's/^effective=\([^ ]*\).*/\1/p' | head -n1); lev=$(printf '%s\n' "$out" | sed -n 's/.*level=\([0-9][0-9]*\).*/\1/p' | head -n1)
  ceil=$(v242_json_str_field "$STATE/governor.json" ceiling)
  [ -n "$ceil" ] || ceil=pedestal; [ -n "$lev" ] || lev=0
  V242_GOV_LEVEL=$lev; V242_GOV_CEILING=$ceil; V242_GOV_SENSOR=1; V242_GOV_EFFECTIVE=${eff:-$desired}
  return 0
}

# ---- F5 dev TRIAL tick: expire -> restore prev/basedOn (§7) ----
v242_dev_tick() { # $1 now
  local now="$1" exp id prev cur
  [ "$(v242_conf_get DEV_MODE 0)" = 1 ] || return 0
  [ -f "$STATE/dev-trial.json" ] || return 0
  exp=$(v242_json_num_field "$STATE/dev-trial.json" expires)
  id=$(v242_json_str_field "$STATE/dev-trial.json" id)
  prev=$(v242_json_str_field "$STATE/dev-trial.json" prev)
  [ -n "$exp" ] || return 0
  if [ "$now" -ge "$exp" ] 2>/dev/null; then
    [ -n "$prev" ] && echo "$prev" > "$STATE/global-mode"
    rm -f "$STATE/dev-trial.json"
    echo "dev trial expired: $id -> $prev" >> "$STATE/dev-apply.log"
  fi
  return 0
}
# dev override (最简): if $STATE/dev-active exists and DEV_MODE=1 then desired is its mode
v242_dev_override() {
  [ "$(v242_conf_get DEV_MODE 0)" = 1 ] || return 1
  [ -f "$STATE/dev-active" ] || return 1
  cat "$STATE/dev-active" 2>/dev/null | tr -cd 'a-z'; echo
}
# dev lock check hook: any locked profile whose valueHash mismatches is rejected upstream (v242_dev.py).

# ---- ledger hook for node_write (§13.6) ----
v242_ledger_before() { # path original seq
  if [ -f "$LIVE/bin/v242/ledger.sh" ]; then
    command -v ledger_record_first >/dev/null 2>&1 || . "$LIVE/bin/v242/ledger.sh" 2>/dev/null || return 0
    ledger_record_first "$1" "$2" guard "${3:-0}" 2>/dev/null || true
  fi
}

# ---- native backend apply (delegates to the TSV interpreter) ----
v242_native_apply() { # $1 mode $2 scope $3 seq
  [ -f "$LIVE/bin/v242/native-apply.sh" ] || return 1
  HP_LIVE="$LIVE" HP_STATE_DIR="$STATE" HP_V242_SEQ="${3:-0}" sh "$LIVE/bin/v242/native-apply.sh" apply "$1" "$2"
}

# ---- write decision.json (full snapshot, §13.2) ----
v242_write_decision() { # many globals: SEQ TS SCREEN CHARGING FG_PKG FG_ACT SEL... GOV... EFF APPLY
  local rulejson=null
  [ -n "${V242_SEL_RULE:-}" ] && rulejson="\"$V242_SEL_RULE\""
  printf '{"schema":1,"seq":%s,"ts":%s,"screen":%s,"charging":%s,"fg":{"pkg":"%s","activity":"%s","src":"%s"},"desired":{"mode":"%s","scope":"%s","source":"%s","rule_id":%s},"governor":{"level":%s,"ceiling":"%s","desired_before":"%s","effective":"%s"},"backend":"%s","apply":{"ok":%s}}\n' \
    "${V242_DEC_SEQ:-0}" "${V242_DEC_TS:-0}" "${V242_DEC_SCREEN:-true}" "${V242_DEC_CHARGING:-false}" \
    "${V242_SEL_FG_PKG:-}" "${V242_SEL_FG_ACT:-}" "${V242_SEL_SOURCE:-global}" \
    "${V242_SEL_MODE:-balance}" "${V242_SEL_SCOPE:-app}" "${V242_SEL_SOURCE:-global}" "$rulejson" \
    "${V242_GOV_LEVEL:-0}" "${V242_GOV_CEILING:-pedestal}" "${V242_SEL_MODE:-balance}" "${V242_DEC_EFFECTIVE:-${V242_SEL_MODE:-balance}}" \
    "$(v242_conf_get BACKEND native)" "${V242_DEC_APPLY_OK:-false}" \
    > "$STATE/decision.json.tmp.$$" 2>/dev/null && mv -f "$STATE/decision.json.tmp.$$" "$STATE/decision.json" 2>/dev/null
  return 0
}

# ---- F1 main guard tick: decision_select -> governor -> effective -> apply ----
v242_guard_tick() {
  local now screen charging seq seq_after selmode eff used_scope fstate ok ov gameflag
  v242_control_lock_acquire || return 1
  [ "$(cat "$STATE/managed" 2>/dev/null)" != exiting ] || { v242_control_lock_release; return 1; }
  now=$(date +%s 2>/dev/null || echo 0); V242_NOW=$now
  screen=$(v242_screen_on); charging=$(v242_charging)
  v242_dev_tick "$now"
  v242_select_desired
  selmode=$V242_SEL_MODE
  if [ "$selmode" = "camera:boost" ]; then
    # camera 租约: level<=1 放行; level>=2 取消 boost 回租约前 base 档
    v242_governor_step "$(cat "$STATE/camera.base-mode" 2>/dev/null || echo balance)" 1 0
    if [ "$V242_GOV_LEVEL" -le 1 ]; then eff="camera:boost"; used_scope=app
    else eff=$(v242_minmode "$(cat "$STATE/camera.base-mode" 2>/dev/null || echo balance)" "$V242_GOV_CEILING"); used_scope=app; fi
  else
    # F5 dev override: active dev trial (simple state) wins as desired
    ov=$(v242_dev_override 2>/dev/null || true); [ -n "$ov" ] && [ "$V242_SEL_SOURCE" = global ] && selmode=$ov
    gameflag=0; [ "$V242_SEL_SCOPE" = game ] && gameflag=1
    v242_governor_step "$selmode" "$screen" "$gameflag"
    eff=$V242_GOV_EFFECTIVE
    used_scope=$V242_SEL_SCOPE
    if [ "$screen" = 0 ]; then :; fi
  fi

  seq=$(v242_seq_next)
  V242_DEC_SEQ=$seq; V242_DEC_TS=$now
  [ "$screen" = 1 ] && V242_DEC_SCREEN=true || V242_DEC_SCREEN=false
  [ "$charging" = 1 ] && V242_DEC_CHARGING=true || V242_DEC_CHARGING=false
  V242_DEC_EFFECTIVE=$eff; V242_DEC_APPLY_OK=false
  v242_write_decision

  # Carry: write effective BEFORE backend; state files only ever carry effective.
  printf '%s:%s\n' "$eff" "$used_scope" > "$STATE/thread-mode.tmp.$$" && mv -f "$STATE/thread-mode.tmp.$$" "$STATE/thread-mode"
  if [ "$used_scope" = inactive ]; then fstate="$eff:inactive"; else fstate="$eff:active"; fi
  printf '%s\n' "$fstate" > "$STATE/frequency-state.tmp.$$" && mv -f "$STATE/frequency-state.tmp.$$" "$STATE/frequency-state"

  ok=false
  if [ -f "$LIVE/bin/v242/native-apply.sh" ]; then
    if HP_LIVE="$LIVE" HP_STATE_DIR="$STATE" HP_V242_SEQ="$seq" sh "$LIVE/bin/v242/native-apply.sh" apply "$eff" "$used_scope" >/dev/null 2>&1; then ok=true; fi
  fi
  V242_DEC_APPLY_OK=$ok
  v242_write_decision

  # seq re-check: if another writer moved seq during our apply, do not trust this result.
  seq_after=$(v242_seq_get)
  if [ -n "$seq_after" ] && [ "$seq_after" != "$seq" ]; then
    v242_control_lock_release
    return 1
  fi
  v242_control_lock_release

  # boot healthy accounting: 30s of successful guard after apply
  if [ "$ok" = true ] && [ -f "$STATE/boot.json" ]; then
    local st
    st=$(cat "$STATE/boot.stable-since" 2>/dev/null | tr -cd '0-9')
    if [ -z "$st" ]; then echo "$now" > "$STATE/boot.stable-since"
    elif [ $((now - st)) -ge 30 ]; then sh "$LIVE/bin/v242/bootguard.sh" healthy >/dev/null 2>&1 || true; fi
  fi
  [ "$ok" = true ]
  return $?
}
