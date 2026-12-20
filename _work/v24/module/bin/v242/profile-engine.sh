#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — native backend 预设解释器（骨架，消费 pack/profile.v242.tsv）
# 用法:
#   profile-engine.sh --tsv <file> dump <mode> <scope>    # 展开 @preset，打印扁平 op 列表
#   profile-engine.sh --tsv <file> stats                  # 行数/操作类型
# 设计: 运行时不解析 JSON，只按 TSV 行序回放；@preset 递归展开（深度上限 4，环检测）；
#       未识别 op 在编译期已被 profile-compile.py 拒绝，运行时遇到即 FATAL。
set -u
SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
TSV="${PROFILE_TSV:-$SELF_DIR/../../pack/profile.v242.tsv}"
if [ "${1:-}" = "--tsv" ]; then TSV="$2"; shift 2; fi
CMD="${1:-}"; shift 2>/dev/null || true

case "$CMD" in
dump)
  [ $# -ge 2 ] || { echo "dump needs <mode> <scope>" >&2; exit 2; }
  awk -F '\t' -v mode="$1" -v scope="$2" '
  { rec[NR]=$0 }
  $1=="PRESET" { nm=$2; pcount[nm]++; line=$3; for(j=4;j<=NF;j++) line=line "\t" $j; prow[nm, pcount[nm]]=line }
  END {
    ok=0
    for (i=1;i<=NR;i++) {
      nf=split(rec[i], f, "\t");
      if (f[1]=="SCHEME" && f[2]==mode && f[3]==scope) {
        ok=1; s=""; for(j=4;j<=nf;j++) s=s (j==4?"":"\t") f[j];
        n2=split(s, gg, "\t"); expand(gg, n2, 0)
      }
    }
    if (!ok) { print "FATAL unknown scheme " mode "/" scope > "/dev/stderr"; exit 2 }
  }
  function expand(f, nf, depth,   nm, i, g, n3) {
    if (f[1] == "@preset") {
      nm=f[2];
      if (depth >= 4) { print "FATAL preset depth" > "/dev/stderr"; exit 2 }
      if (on[nm]) { print "FATAL preset cycle " nm > "/dev/stderr"; exit 2 }
      on[nm]=1
      for (i=1;i<=pcount[nm];i++) { n3=split(prow[nm,i], g, "\t"); expand(g, n3, depth+1) }
      delete on[nm]; return
    }
    printf "%s", f[1]; for(i=2;i<=nf;i++) printf "\t%s", f[i]; printf "\n"
  }
  ' "$TSV"
  ;;
stats)
  awk -F '\t' 'NR>1 {c[$1]++} END {for(k in c) printf "%s=%d ", k, c[k]; print ""}' "$TSV"
  ;;
*)
  echo "usage: profile-engine.sh [--tsv f] dump <mode> <scope> | stats" >&2; exit 2 ;;
esac
