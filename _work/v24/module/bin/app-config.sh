#!/system/bin/sh
# X200s v2.4 application inventory/labels helper. Public access is only through
# webapi.sh; the "mode" helper is internal (validated package argument only).
[ -n "${PATH##*/data/adb/ksu/bin*}" ] && PATH="/data/adb/ksu/bin:/data/adb/magisk:/data/adb/ap/bin:/system/bin:/system/xbin:/vendor/bin:$PATH"
export PATH
LIVE="${LIVE:-/data/adb/hp_scene_n1_live}"
[ -r "$LIVE/common.sh" ] || exit 1
. "$LIVE/common.sh"

TAB=$(printf '\t')
# mksh has the fast `print -r --` builtin; dash (test fixtures) does not.
if command -v print >/dev/null 2>&1; then
  appcfg_row() { print -r -- "$1"; }
else
  appcfg_row() { printf '%s\n' "$1"; }
fi
LABEL_CACHE="$STATE/app-labels.cache"
APP_LABEL_CACHE="$STATE/app-labels.os.cache"
APP_LABEL_DEX="$LIVE/bin/app-labels.dex"
META_CACHE="$STATE/app-meta.cache"
XML="$SCENE/shared_prefs/powercfg.xml"
VALID_MODES='powersave|balance|performance|fast'

app_labels_scan() {
  [ -r "$APP_LABEL_DEX" ] || return 1
  local raw="$APP_LABEL_CACHE.raw.$$" out="$APP_LABEL_CACHE.new.$$"
  CLASSPATH="$APP_LABEL_DEX" /system/bin/app_process /system/bin AppLabels > "$raw" 2>/dev/null || { rm -f "$raw"; return 1; }
  awk -F '\t' 'NF >= 2 && $1 ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ && $2 != "" && $2 != "null" { gsub(/[\r\t]/, " ", $2); print $1 "\t" $2 }' "$raw" > "$out" || { rm -f "$raw" "$out"; return 1; }
  chmod 600 "$out" 2>/dev/null || :
  mv -f "$out" "$APP_LABEL_CACHE" || { rm -f "$raw" "$out"; return 1; }
  rm -f "$raw"
  return 0
}

is_valid_pkg() {
  case "$1" in
    ''|*[!A-Za-z0-9_.]*) return 1 ;;
  esac
  printf '%s\n' "$1" | grep -Eq '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'
}

# ---------- SharedPreferences XML (real Scene database) ----------
xml_mode_for_pkg() {
  local pkg=$1
  [ -r "$XML" ] || return 2
  awk -v key="$pkg" '
    BEGIN { found=0 }
    {
      gsub(/<string/, "\n<string")
      n=split($0, lines, "\n")
      for (i=1; i<=n; i++) {
        line=lines[i]
        if (line !~ /<string[ \t>]/ || line !~ /<\/string>/) continue
        if (!match(line, /name="[^"]+"/)) continue
        nm=substr(line, RSTART+6, RLENGTH-7)
        if (nm != key) continue
        s=line
        sub(/^.*<string[^>]*>/, "", s)
        sub(/<\/string>.*$/, "", s)
        gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", s)
        val=s; found=1
      }
    }
    END { if (found) print val; else exit 1 }
  ' "$XML" 2>/dev/null
}

emit_xml_mode_map() {
  [ -r "$XML" ] || return 2
  awk '
    {
      gsub(/<string/, "\n<string")
      n=split($0, lines, "\n")
      for (i=1; i<=n; i++) {
        line=lines[i]
        if (line !~ /<string[ \t>]/ || line !~ /<\/string>/) continue
        if (!match(line, /name="[^"]+"/)) continue
        nm=substr(line, RSTART+6, RLENGTH-7)
        s=line
        sub(/^.*<string[^>]*>/, "", s)
        sub(/<\/string>.*$/, "", s)
        gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", s)
        if (nm ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ && s ~ /^(powersave|balance|performance|fast)$/) {
          gsub(/\t/, " ", s)
          print nm "\t" s
        }
      }
    }
  ' "$XML" 2>/dev/null | LC_ALL=C sort -u -k1,1
}

# ---------- Built-in friendly aliases (used for labels and search terms) ----------
builtin_info() {
  B_LABEL=""
  B_ALIASES=""
  case "$1" in
    com.tencent.mm) B_LABEL="微信"; B_ALIASES="微信|WeChat" ;;
    com.tencent.mobileqq) B_LABEL="QQ"; B_ALIASES="QQ|腾讯QQ" ;;
    com.tencent.tim) B_LABEL="TIM"; B_ALIASES="TIM" ;;
    com.eg.android.AlipayGphone) B_LABEL="支付宝"; B_ALIASES="支付宝|Alipay" ;;
    com.taobao.taobao) B_LABEL="淘宝"; B_ALIASES="淘宝|Taobao" ;;
    com.tmall.wireless) B_LABEL="天猫"; B_ALIASES="天猫|Tmall" ;;
    com.jingdong.app.mall) B_LABEL="京东"; B_ALIASES="京东|JD" ;;
    com.xunmeng.pinduoduo) B_LABEL="拼多多"; B_ALIASES="拼多多|Pinduoduo" ;;
    com.taobao.idlefish) B_LABEL="闲鱼"; B_ALIASES="闲鱼|Idlefish" ;;
    com.sankuai.meituan) B_LABEL="美团"; B_ALIASES="美团|Meituan" ;;
    com.sankuai.meituan.takeoutnew) B_LABEL="美团外卖"; B_ALIASES="美团外卖|Meituan Waimai" ;;
    me.ele) B_LABEL="饿了么"; B_ALIASES="饿了么|Eleme" ;;
    com.sdu.didi.psnger) B_LABEL="滴滴出行"; B_ALIASES="滴滴出行|DiDi" ;;
    com.ss.android.ugc.aweme) B_LABEL="抖音"; B_ALIASES="抖音|Douyin" ;;
    com.ss.android.ugc.aweme.lite) B_LABEL="抖音极速版"; B_ALIASES="抖音极速版|Douyin Lite" ;;
    com.ss.android.ugc.aweme.mobile) B_LABEL="抖音"; B_ALIASES="抖音|Douyin" ;;
    com.ss.android.ugc.trill) B_LABEL="TikTok"; B_ALIASES="TikTok|抖音国际版" ;;
    com.ss.android.ugc.live) B_LABEL="抖音火山版"; B_ALIASES="抖音火山版|火山小视频" ;;
    com.smile.gifmaker) B_LABEL="快手"; B_ALIASES="快手|Kuaishou" ;;
    com.kuaishou.nebula) B_LABEL="快手极速版"; B_ALIASES="快手极速版|Kuaishou Lite" ;;
    com.xingin.xhs) B_LABEL="小红书"; B_ALIASES="小红书|RED" ;;
    tv.danmaku.bili) B_LABEL="哔哩哔哩"; B_ALIASES="哔哩哔哩|B站|Bilibili" ;;
    com.bilibili.app.in) B_LABEL="哔哩哔哩"; B_ALIASES="哔哩哔哩|B站|Bilibili" ;;
    com.tencent.qqlive) B_LABEL="腾讯视频"; B_ALIASES="腾讯视频|Tencent Video" ;;
    com.qiyi.video) B_LABEL="爱奇艺"; B_ALIASES="爱奇艺|iQIYI" ;;
    com.youku.phone) B_LABEL="优酷"; B_ALIASES="优酷|Youku" ;;
    com.hunantv.imgo.activity) B_LABEL="芒果TV"; B_ALIASES="芒果TV|Mango TV" ;;
    com.netease.cloudmusic) B_LABEL="网易云音乐"; B_ALIASES="网易云音乐|NetEase Cloud Music" ;;
    com.tencent.qqmusic) B_LABEL="QQ音乐"; B_ALIASES="QQ音乐|QQ Music" ;;
    com.kugou.android) B_LABEL="酷狗音乐"; B_ALIASES="酷狗音乐|Kugou" ;;
    com.kugou.android.lite) B_LABEL="酷狗概念版"; B_ALIASES="酷狗概念版|Kugou Lite" ;;
    com.spotify.music) B_LABEL="Spotify"; B_ALIASES="Spotify" ;;
    com.dragon.read) B_LABEL="番茄免费小说"; B_ALIASES="番茄免费小说|番茄小说" ;;
    io.legado.app.release) B_LABEL="阅读"; B_ALIASES="阅读|Legado" ;;
    com.android.camera) B_LABEL="相机"; B_ALIASES="相机|Camera" ;;
    com.vivo.gallery) B_LABEL="相册"; B_ALIASES="相册|图库|Gallery" ;;
    com.android.settings) B_LABEL="设置"; B_ALIASES="设置|Settings" ;;
    com.android.dialer) B_LABEL="电话"; B_ALIASES="电话|拨号|Phone" ;;
    com.android.contacts) B_LABEL="联系人"; B_ALIASES="联系人|通讯录|Contacts" ;;
    com.android.mms) B_LABEL="信息"; B_ALIASES="信息|短信|Messages" ;;
    com.android.deskclock) B_LABEL="时钟"; B_ALIASES="时钟|闹钟|Clock" ;;
    com.android.calendar) B_LABEL="日历"; B_ALIASES="日历|Calendar" ;;
    com.android.chrome) B_LABEL="Chrome"; B_ALIASES="Chrome|谷歌浏览器" ;;
    com.google.android.youtube) B_LABEL="YouTube"; B_ALIASES="YouTube" ;;
    com.omarea.vtools) B_LABEL="Scene"; B_ALIASES="Scene|omarea" ;;
    com.termux) B_LABEL="Termux"; B_ALIASES="Termux|终端" ;;
    com.topjohnwu.magisk) B_LABEL="Magisk"; B_ALIASES="Magisk|面具" ;;
    com.openai.chatgpt) B_LABEL="ChatGPT"; B_ALIASES="ChatGPT|OpenAI" ;;
    com.deepseek.chat) B_LABEL="DeepSeek"; B_ALIASES="DeepSeek" ;;
    org.telegram.messenger) B_LABEL="Telegram"; B_ALIASES="Telegram|电报" ;;
    com.kwai.video) B_LABEL="快手"; B_ALIASES="快手|Kwai" ;;
    *) ;;
  esac
}

# ---------- Installed inventory ----------
parse_installed_stream() {
  awk '
    /^package:/ {
      line=$0; sub(/^package:/, "", line); sub(/\r$/, "", line)
      idx=0
      for (i=length(line); i>=1; i--) {
        if (substr(line, i, 1)=="=") { idx=i; break }
      }
      if (idx>0) { path=substr(line, 1, idx-1); pkg=substr(line, idx+1) }
      else { path=""; pkg=line }
      if (pkg ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/) {
        gsub(/\t/, "", path)
        print pkg "\t" path
      }
    }
  ' | LC_ALL=C sort -u
}

get_installed() {
  local out rc bb
  out=$(ipc package list packages -f --user 0 2>/dev/null)
  rc=$?
  if [ "$rc" != 0 ]; then
    out=""
  fi
  printf '%s\n' "$out" | parse_installed_stream > "$1"
  [ -s "$1" ] && return 0
  # Fallback to pm (without paths; paths are fetched only for bounded aapt work).
  bb=$(hp_busybox)
  if [ -n "$bb" ]; then
    out=$(exec_clean "$bb" timeout -s KILL 10 /system/bin/pm list packages --user 0 2>/dev/null)
  else
    out=$(exec_clean /system/bin/pm list packages --user 0 2>/dev/null)
  fi
  [ $? = 0 ] || return 1
  printf '%s\n' "$out" | parse_installed_stream > "$1"
  [ -s "$1" ]
}

# ---------- Package metadata from dumpsys package (one bulk read) ----------
scan_package_meta() {
  local outfile=$1 bb
  : > "$outfile"
  bb=$(hp_busybox)
  if [ -n "$bb" ]; then
    exec_clean "$bb" timeout -s KILL 4 /system/bin/dumpsys package 2>/dev/null | awk -F '[\t]' '
      function emit() {
        if (cur!="" && vc!="") print cur "\t" vc "\t" lu "\t" nl
      }
      /^[ \t]*Package \[/ {
        emit()
        cur=$0; sub(/^.*Package \[/, "", cur); sub(/\].*$/, "", cur)
        vc=""; lu=""; nl=""
        next
      }
      cur!="" {
        line=$0
        if (line ~ /^[ \t]*versionCode=/) {
          s=line; sub(/^[ \t]*versionCode=/, "", s); sub(/[ \t].*$/, "", s); vc=s
        } else if (line ~ /^[ \t]*lastUpdateTime=/) {
          s=line; sub(/^[ \t]*lastUpdateTime=/, "", s); sub(/[ \r]+$/, "", s); gsub(/\t/, " ", s); lu=s
        } else if (line ~ /^[ \t]*nonLocalizedLabel=/) {
          s=line; sub(/^[ \t]*nonLocalizedLabel=/, "", s); sub(/[ \r]+$/, "", s)
          if (s=="null") s=""; gsub(/\t/, " ", s); nl=s
        }
      }
      END { emit() }
    ' > "$outfile"
  else
    exec_clean /system/bin/dumpsys package 2>/dev/null | awk -F '[\t]' '
      function emit() {
        if (cur!="" && vc!="") print cur "\t" vc "\t" lu "\t" nl
      }
      /^[ \t]*Package \[/ {
        emit()
        cur=$0; sub(/^.*Package \[/, "", cur); sub(/\].*$/, "", cur)
        vc=""; lu=""; nl=""
        next
      }
      cur!="" {
        line=$0
        if (line ~ /^[ \t]*versionCode=/) {
          s=line; sub(/^[ \t]*versionCode=/, "", s); sub(/[ \t].*$/, "", s); vc=s
        } else if (line ~ /^[ \t]*lastUpdateTime=/) {
          s=line; sub(/^[ \t]*lastUpdateTime=/, "", s); sub(/[ \r]+$/, "", s); gsub(/\t/, " ", s); lu=s
        } else if (line ~ /^[ \t]*nonLocalizedLabel=/) {
          s=line; sub(/^[ \t]*nonLocalizedLabel=/, "", s); sub(/[ \r]+$/, "", s)
          if (s=="null") s=""; gsub(/\t/, " ", s); nl=s
        }
      }
      END { emit() }
    ' > "$outfile"
  fi
}

merge_meta_cache() {
  local newfile=$1 oldfile=$2 outfile=$3
  if [ ! -s "$newfile" ]; then
    [ -f "$oldfile" ] || : > "$oldfile"
    return 0
  fi
  [ -f "$oldfile" ] || : > "$oldfile"
  awk -F '\t' -v OFS='\t' '
    FILENAME==ARGV[1] {
      ov[$1]=$2; olu[$1]=$3; onl[$1]=$4; seen[$1]=1; next
    }
    {
      p=$1
      nl=$4
      # Preserve an older nonLocalizedLabel only if the package key is unchanged.
      if (nl=="" && (p in seen) && $2==ov[p] && $3==olu[p]) nl=onl[p]
      print p, $2, $3, nl
      written[p]=1
    }
    END {
      for (p in seen) if (!(p in written)) print p, ov[p], olu[p], onl[p]
    }
  ' "$oldfile" "$newfile" > "$outfile" 2>/dev/null && mv -f "$outfile" "$oldfile" 2>/dev/null || rm -f "$outfile" 2>/dev/null
}

# ---------- AAPT/AAPT2 badging label (strictly bounded and incremental) ----------
find_aapt_tools() {
  AAPT2=""
  AAPT=""
  local p
  p=$(command -v aapt2 2>/dev/null)
  case "$p" in /*) [ -x "$p" ] && AAPT2=$p ;; esac
  p=$(command -v aapt 2>/dev/null)
  case "$p" in /*) [ -x "$p" ] && AAPT=$p ;; esac
  [ -n "$AAPT2" ] || for p in /system/bin/aapt2 /system/xbin/aapt2 /data/adb/ksu/bin/aapt2; do
    [ -x "$p" ] && { AAPT2=$p; break; }
  done
  [ -n "$AAPT" ] || for p in /system/bin/aapt /system/xbin/aapt /data/adb/ksu/bin/aapt; do
    [ -x "$p" ] && { AAPT=$p; break; }
  done
}

extract_badging_label() {
  awk '
    function unq(s) {
      if (substr(s,1,1)==sprintf("%c",39)) s=substr(s,2)
      if (substr(s,length(s),1)==sprintf("%c",39)) s=substr(s,1,length(s)-1)
      return s
    }
    /^application-label:/ {
      s=$0; sub(/^application-label:/, "", s); print unq(s); found=1; exit
    }
    /^application-label-/ {
      if (fallback=="") { s=$0; sub(/^application-label-[^:]+:/, "", s); fallback=unq(s) }
      cnt++
      if (cnt>=8) { done=1; exit }
    }
    END {
      if (!found && fallback!="") print fallback
    }
  '
}

resolve_aapt_label() {
  local apk=$1 tool raw bb name
  A_LABEL=""
  A_SOURCE=""
  for tool in "$AAPT2" "$AAPT"; do
    [ -n "$tool" ] || continue
    name=${tool##*/}
    bb=$(hp_busybox)
    if [ -n "$bb" ]; then
      raw=$(exec_clean "$bb" timeout -s KILL 1 "$tool" dump badging "$apk" 2>/dev/null | extract_badging_label)
    else
      raw=$("$tool" dump badging "$apk" 2>/dev/null | extract_badging_label)
    fi
    [ -n "$raw" ] || continue
    raw=$(printf '%s' "$raw" | tr -d '\r' | tr '\t' ' ' | tr -d '\000')
    # strip leading/trailing whitespace
    raw=$(printf '%s\n' "$raw" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    if [ -n "$raw" ]; then
      A_LABEL=$raw
      A_SOURCE=$name
      return 0
    fi
  done
  return 1
}

apk_path_for_pkg() {
  local out
  out=$(ipc package path "$1" 2>/dev/null)
  case "$out" in
    package:/*)
      out=${out#package:}
      out=$(printf '%s' "$out" | head -n 1 | tr -d '\r\n')
      [ -r "$out" ] && { printf '%s\n' "$out"; return 0; }
      ;;
  esac
  return 1
}

# ---------- Category / game lookup (pack/categories.json + _games.json tokens) ----------
build_catmap() {
  local out=$1
  : > "$out"
  if [ -r "$LIVE/pack/categories.json" ]; then
    awk '
      /"category"[ \t]*:/ {
        s=$0; sub(/^.*"category"[ \t]*:[ \t]*"/, "", s); sub(/".*$/, "", s)
        for (i=1; i<=n; i++) if (p[i]!="" && s!="") print p[i] "\t" s
        n=0
        next
      }
      /"packages"[ \t]*:[ \t]*\[/ { inpkg=1; next }
      inpkg && /\]/ { inpkg=0; next }
      inpkg {
        s=$0
        if (match(s, /"[^"]+"/)) {
          pkg=substr(s, RSTART+1, RLENGTH-2)
          if (pkg ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/) p[++n]=pkg
        }
      }
    ' "$LIVE/pack/categories.json" >> "$out" 2>/dev/null
  fi
  # _games.json is normally a Scene preset object, not a package array.  Any
  # package-shaped string in it is treated as a game; known game categories
  # below are also marked isGame by the output formatter.
  if [ -r "$LIVE/pack/_games.json" ]; then
    tr '"' '\n' < "$LIVE/pack/_games.json" 2>/dev/null | grep -E '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$' | while IFS= read -r p; do
      printf '%s\tGame\n' "$p"
    done >> "$out"
  fi
  LC_ALL=C sort -u "$out" -o "$out" 2>/dev/null || :
}

recommend_for_category() {
  case "$1" in
    Game|GenshinImpact|CPUBenchmark|GPUBenchmark) printf 'performance' ;;
    Camera) printf 'balance' ;;
    ShortVideo|Video|Reader|Music|IM|Launcher|ScrollOpt|WhiteList|Apps) printf 'powersave' ;;
    *) printf 'balance' ;;
  esac
}

# ---------- apps-list ----------
cmd_list() {
  local tmpbase installed meta_new meta_merged joined updates outfile catmap cache_out
  local pkg path vc lu nl clabel csource label label_source names configured isgame cat rec
  local B_LABEL B_ALIASES A_LABEL A_SOURCE db_available=false xmlmap
  local aapt_left=16 label_deadline now label_start tab
  local results
  tmpbase="$STATE/.appcfg.$$"
  installed="${tmpbase}.installed"
  meta_new="${tmpbase}.meta.new"
  meta_merged="${tmpbase}.meta.merged"
  joined="${tmpbase}.joined"
  updates="${tmpbase}.updates"
  outfile="${tmpbase}.out.tsv"
  catmap="${tmpbase}.catmap"
  xmlmap="${tmpbase}.xmlmap"
  cache_out="${tmpbase}.cache.new"
  : > "$updates"
  : > "$outfile"
  : > "$xmlmap"
  [ -f "$META_CACHE" ] || : > "$META_CACHE"
  [ -f "$LABEL_CACHE" ] || : > "$LABEL_CACHE"
  [ -s "$APP_LABEL_CACHE" ] || app_labels_scan 2>/dev/null || :
  [ -f "$APP_LABEL_CACHE" ] || : > "$APP_LABEL_CACHE"

  cleanup_list_tmp() { rm -f "$installed" "$meta_new" "$meta_merged" "$joined" "$updates" "$outfile" "$catmap" "$xmlmap" "$cache_out" 2>/dev/null; }
  trap 'cleanup_list_tmp' EXIT
  trap 'cleanup_list_tmp; exit 143' HUP INT TERM

  # A previous hard timeout (SIGKILL) cannot run the trap above.  Drop its
  # per-invocation scratch files once that worker PID is gone, so timed-out
  # WebUI loads do not accumulate snapshots in the live state directory.
  for old in "$STATE"/.appcfg.*; do
    [ -e "$old" ] || continue
    oldpid=${old##*/.appcfg.}
    oldpid=${oldpid%%.*}
    case "$oldpid" in ''|*[!0-9]*) continue ;; esac
    [ "$oldpid" = "$$" ] || [ -d "/proc/$oldpid" ] || rm -f "$old" 2>/dev/null || :
  done

  if ! get_installed "$installed"; then
    cleanup_list_tmp
    printf '%s\n' '{"ok":false,"error":"无法读取已安装应用列表","code":"E_PACKAGES"}'
    return 3
  fi

  # Metadata cache refresh; if dumpsys times out the old cache is still usable.
  scan_package_meta "$meta_new"
  merge_meta_cache "$meta_new" "$META_CACHE" "$meta_merged" || :

  if [ -r "$XML" ]; then
    db_available=true
    emit_xml_mode_map > "$xmlmap" 2>/dev/null || :
  fi
  build_catmap "$catmap"

  # Join installed + metadata + label cache + xml + category.
  awk -F '\t' -v OFS='\t' '
    FILENAME==ARGV[1] {
      if (NF>=2) { xm[$1]=$2 } next
    }
    FILENAME==ARGV[2] {
      if (NF>=2) { cm[$1]=$2 } next
    }
    FILENAME==ARGV[3] {
      mv[$1]=$2; ml[$1]=$3; mnl[$1]=$4; next
    }
    FILENAME==ARGV[4] {
      cv[$1]=$2; cl[$1]=$3; clabel[$1]=$4; csrc[$1]=$5; next
    }
    FILENAME==ARGV[5] {
      if (NF>=2) al[$1]=$2; next
    }
    {
      p=$1; path=$2
      vc=mv[p]; lu=ml[p]; nl=mnl[p]
      if (vc!="" && cv[p]==vc && cl[p]==lu) { lab=clabel[p]; src=csrc[p] }
      else { lab=""; src="" }
      if (lab=="" && al[p]!="") { lab=al[p]; src="applabel" }
      # Dash/mksh `read` collapses runs of IFS whitespace (a tab), so
      # adjacent empty columns would silently shift the remaining fields.
      # Emit a non-empty sentinel for every optional column and decode below.
      # The pm fallback has no APK path on each inventory row; sentinel it too,
      # otherwise IFS whitespace collapsing in `read` shifts every later field.
      print p, (path==""?"~":path), (vc==""?"~":vc), (lu==""?"~":lu), (nl==""?"~":nl), (lab==""?"~":lab), (src==""?"~":src), (xm[p]==""?"~":xm[p]), (cm[p]==""?"~":cm[p])
    }
  ' "$xmlmap" "$catmap" "$META_CACHE" "$LABEL_CACHE" "$APP_LABEL_CACHE" "$installed" > "$joined"

  find_aapt_tools
  label_start=$(date +%s 2>/dev/null || echo 0)
  label_deadline=$((label_start + 8))
  now=$label_start

  while IFS="$TAB" read -r pkg path vc lu nl clabel csource configured cat; do
    [ -n "$pkg" ] || continue
    [ "$path" = "~" ] && path=""
    [ "$vc" = "~" ] && vc=""
    [ "$lu" = "~" ] && lu=""
    [ "$nl" = "~" ] && nl=""
    [ "$clabel" = "~" ] && clabel=""
    [ "$csource" = "~" ] && csource=""
    [ "$configured" = "~" ] && configured=""
    [ "$cat" = "~" ] && cat=""
    builtin_info "$pkg"
    label=""
    label_source=""
    local failed_cache=false
    if [ -n "$nl" ] && [ "$nl" != null ]; then
      label=$nl; label_source=nonLocalized
    elif [ -n "$csource" ]; then
      if [ "$csource" = failed ]; then
        failed_cache=true
      elif [ -n "$clabel" ]; then
        label=$clabel; label_source=$csource
      fi
    fi
    if [ -z "$label" ]; then
      if [ -n "$B_LABEL" ]; then
        label=$B_LABEL; label_source=builtin
      elif [ "$failed_cache" != true ] && [ "$aapt_left" -gt 0 ] && { [ -n "$AAPT2" ] || [ -n "$AAPT" ]; }; then
        now=$(date +%s 2>/dev/null || echo 0)
        if [ "$now" -lt "$label_deadline" ]; then
          local apk=""
          apk=$path
          if [ -z "$apk" ] || [ ! -r "$apk" ]; then apk=$(apk_path_for_pkg "$pkg" 2>/dev/null); fi
          aapt_left=$((aapt_left - 1))
          if [ -n "$apk" ] && [ -r "$apk" ]; then
            if resolve_aapt_label "$apk"; then
              label=$A_LABEL; label_source=$A_SOURCE
            fi
          fi
          if [ -z "$label" ]; then
            # Remember the failed attempt for this exact package version, so
            # later refreshes can make progress on other packages.
            if [ -n "$vc" ]; then
              printf '%s\t%s\t%s\t\tfailed\n' "$pkg" "$vc" "$lu" >> "$updates"
            fi
          fi
        fi
      fi
    fi
    [ -n "$label" ] || { label=$pkg; label_source=package; }
    case "$label_source" in
      nonLocalized|aapt2|aapt)
        if [ -n "$vc" ]; then
          label=$(printf '%s' "$label" | tr '\t\r\n' '   ')
          appcfg_row "$pkg$TAB$vc$TAB$lu$TAB$label$TAB$label_source" >> "$updates"
        fi
        ;;
      *) ;;
    esac

    configured=${configured:-}
    case "$configured" in powersave|balance|performance|fast) ;; *) configured="" ;; esac
    isgame=false
    case "$cat" in
      Game|GenshinImpact) isgame=true ;;
    esac
    # Keep row formatting in this shell (instead of command substitution per
    # package): on device OriginOS mksh forks are expensive and 500+ installed
    # packages otherwise overrun the 20s WebAPI budget.  Same mapping as
    # recommend_for_category above.
    rec=balance
    case "$cat" in
      Game|GenshinImpact|CPUBenchmark|GPUBenchmark) rec=performance ;;
      Camera) rec=balance ;;
      ShortVideo|Video|Reader|Music|IM|Launcher|ScrollOpt|WhiteList|Apps) rec=powersave ;;
    esac
    # names: package + built-in aliases + resolved label (deduplicated below).
    names="$pkg|$B_ALIASES"
    case "|$names|" in
      *"|$label|"*) ;;
      *) [ "$label" != "$pkg" ] && names="$names|$label" ;;
    esac
    [ -n "$cat" ] || cat="Unknown"
    appcfg_row "$pkg$TAB$label$TAB$names$TAB$configured$TAB$isgame$TAB$rec$TAB$cat"
  done < "$joined" > "$outfile"

  # Persist label cache for installed packages only, merging new results.
  if [ -s "$updates" ]; then
    awk -F '\t' -v OFS='\t' '
      FILENAME==ARGV[1] { inst[$1]=1; next }
      FILENAME==ARGV[2] { upd[$1]=$0; next }
      {
        if ($1 in upd) next
        if ($1 in inst) print $0
      }
      END { for (p in upd) print upd[p] }
    ' "$installed" "$updates" "$LABEL_CACHE" > "$cache_out" 2>/dev/null && {
      chmod 600 "$cache_out" 2>/dev/null || :
      mv -f "$cache_out" "$LABEL_CACHE" 2>/dev/null || :
    }
  else
    # Prune cache entries for uninstalled packages on successful refresh.
    if [ -s "$LABEL_CACHE" ]; then
      awk -F '\t' -v OFS='\t' '
        FILENAME==ARGV[1] { inst[$1]=1; next }
        { if ($1 in inst) print $0 }
      ' "$installed" "$LABEL_CACHE" > "$cache_out" 2>/dev/null && {
        chmod 600 "$cache_out" 2>/dev/null || :
        mv -f "$cache_out" "$LABEL_CACHE" 2>/dev/null || :
      }
    fi
  fi

  # Final JSON.  Labels/aliases have no control characters; escape quotes/slashes.
  awk -F '\t' -v db="$db_available" '
    function esc(s) {
      gsub(/[[:cntrl:]]/, " ", s)
      gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); gsub(/\t/, "\\t", s); gsub(/\r/, "\\r", s)
      return s
    }
    BEGIN {
      printf "{\"ok\":true,\"version\":\"v2.4.1\",\"databaseAvailable\":%s,\"packages\":[", db
      n=0; conf=0
    }
    {
      pkg=$1; label=$2; names=$3; cfg=$4; game=$5; rec=$6; cat=$7
      nn=split(names, arr, "|")
      js=""
      for (k in seen) delete seen[k]
      for (i=1; i<=nn; i++) {
        if (arr[i]=="" || arr[i] in seen) continue
        seen[arr[i]]=1
        if (js!="") js=js ","
        js=js "\"" esc(arr[i]) "\""
      }
      if (n>0) printf ","
      printf "{\"package\":\"%s\",\"label\":\"%s\",\"names\":[%s],\"configuredMode\":", esc(pkg), esc(label), js
      if (cfg=="") printf "null"; else { printf "\"%s\"", esc(cfg); conf++ }
      printf ",\"isGame\":%s,\"recommendedMode\":\"%s\",\"category\":", (game=="true" ? "true" : "false"), esc(rec)
      if (cat=="") printf "null"; else printf "\"%s\"", esc(cat)
      printf "}"
      n++
    }
    END {
      printf "],\"total\":%d,\"totalConfigured\":%d}\n", n, conf
    }
  ' "$outfile"
  cleanup_list_tmp
  return 0
}

cmd_mode() {
  local pkg=$1
  is_valid_pkg "$pkg" || { printf 'E_PACKAGE\n'; return 2; }
  if [ ! -r "$XML" ]; then return 2; fi
  xml_mode_for_pkg "$pkg"
}

case "${1:-}" in
  list) cmd_list ;;
  labels) app_labels_scan ;;
  mode) cmd_mode "${2:-}" ;;
  *) printf '%s\n' '{"ok":false,"error":"未知应用配置命令","code":"E_USAGE"}'; exit 2 ;;
esac
exit $?
