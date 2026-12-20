#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 M0 —— 快照双向 diff
# 用法: sh tools/snapshot-diff.sh <baseline-nodes.tsv> <candidate-nodes.tsv> [exceptions.tsv]
# 输出: 逐条 CHANGED/ADDED/MISSING/EXCUSED，末行 SUMMARY；有未豁免差异 exit 1，无差异 exit 0。
# exceptions.tsv 格式: 节点<TAB>原因<TAB>评审人<TAB>日期 （也接受逗号分隔；# 开头为注释）
set -u

if [ $# -lt 2 ]; then echo "usage: snapshot-diff.sh <baseline.tsv> <candidate.tsv> [exceptions.tsv]" >&2; exit 2; fi
BASE=$1; CAND=$2; EX="${3:-}"
[ -f "$BASE" ] || { echo "snapshot-diff: missing $BASE" >&2; exit 2; }
[ -f "$CAND" ] || { echo "snapshot-diff: missing $CAND" >&2; exit 2; }
if [ -n "$EX" ] && [ ! -f "$EX" ]; then echo "snapshot-diff: missing $EX" >&2; exit 2; fi

OUTTMP="${TMPDIR:-/tmp}/snapshot-diff.$$"
awk -F '\t' -v exfile="$EX" '
BEGIN {
  if (exfile != "") {
    while ((getline line < exfile) > 0) {
      gsub(/\r$/, "", line)
      if (line == "" || line ~ /^[[:space:]]*#/) continue
      n = split(line, a, /[\t,]/)
      if (n < 2) continue
      if (a[1] == "node" || a[1] == "节点") continue
      ex[a[1]] = 1
    }
    close(exfile)
  }
}
FNR == NR { if (NF >= 2) base[$1] = $2; next }
{ if (NF >= 2) cand[$1] = $2 }
END {
  total = 0; diff = 0; excused = 0
  for (p in base) {
    total++
    if (!(p in cand)) { if (p in ex) { print "EXCUSED\t" p "\tmissing"; excused++ } else { print "MISSING\t" p "\t" base[p]; diff++ } }
    else if (base[p] != cand[p]) { if (p in ex) { print "EXCUSED\t" p "\tchanged"; excused++ } else { print "CHANGED\t" p "\t" base[p] "\t" cand[p]; diff++ } }
  }
  for (p in cand) if (!(p in base)) { total++; if (p in ex) { print "EXCUSED\t" p "\tadded"; excused++ } else { print "ADDED\t" p "\t" cand[p]; diff++ } }
  print "SUMMARY\tbaseline=" length(base) "\tcandidate=" length(cand) "\tdiff=" diff "\texcused=" excused
  exit (diff == 0 ? 0 : 1)
}' "$BASE" "$CAND" > "$OUTTMP"
rc=$?
LC_ALL=C sort "$OUTTMP"
rm -f "$OUTTMP"
exit $rc
