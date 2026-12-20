#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 — 写节点 ledger（§13.6）
# ledger.tsv: node<TAB>original<TAB>last_written<TAB>writer<TAB>seq<TAB>restored
# 规则: 所有写节点只走 node_write；第一次写前记 original；
#       manage-off 只回 ledger 里我们拥有的节点：回读 current==last_written 才写 original，
#       不等 → 记 conflict 跳过（除 --force）；快照缺失不盲写。
set -u
LEDGER="${HP_LEDGER:-${LIVE:-/data/adb/hp_scene_n1_live}/state/ledger.tsv}"
[ -f "$LEDGER" ] || printf 'node\toriginal\tlast_written\twriter\tseq\trestored\n' > "$LEDGER"

ledger_get() { awk -F '\t' -v n="$1" 'NR>1 && $1==n {print; exit}' "$LEDGER"; }

ledger_record_first() { # node original writer seq
  if ! awk -F '\t' -v n="$1" 'NR>1 && $1==n {f=1} END{exit !f}' "$LEDGER"; then
    printf '%s\t%s\t%s\t%s\t%s\t0\n' "$1" "$2" "$2" "$3" "$4" >> "$LEDGER"
  fi
}

ledger_set_written() { # node value writer seq
  awk -F '\t' -v n="$1" -v v="$2" -v w="$3" -v s="$4" 'BEGIN{OFS="\t"} NR==1{print;next} $1==n{$3=v;$4=w;$5=s} {print}' "$LEDGER" > "$LEDGER.tmp" && mv "$LEDGER.tmp" "$LEDGER"
}

ledger_restore_check() { # node current -> echo restore|conflict|no-entry
  awk -F '\t' -v n="$1" -v cur="$2" 'NR>1 && $1==n { if ($3==cur) print "restore\t"$2; else print "conflict\t"$3"\t"cur; f=1 } END{if(!f) print "no-entry"}' "$LEDGER"
}
