#!/system/bin/sh
# 天玑9400+ X200s v2.4.2 M0 —— 等价性快照采集（只读 /sys、/proc/sys、/dev/cpuset）
# 用法:
#   sh tools/parity-capture.sh --label v241_performance --out /data/local/tmp/parity [--settle 30]
# 说明:
#   * 真机上对同一全局档，分别用 v2.4.1（Scene 模式）与 v2.4.2（native）各采集一次；
#     每次切换档位后停 --settle 秒（默认 30）再采。
#   * 只读：本脚本只做 open/read/hash，不写任何节点。
#   * PARITY_ROOTS 可覆盖采集根（默认 "/sys /proc/sys /dev/cpuset"），
#     PARITY_OUT 可覆盖默认输出目录（默认 ./parity-out）。
#   * 输出 nodes.tsv: <path>\t<sha256>\t<size>  （按 path 排序）
#          meta.txt : label/capture_time/fingerprint + 节点计数
#   * 用法示例（真机）:
#       sh tools/parity-capture.sh --label v241_performance --out parity/v241/performance --settle 30
#       sh tools/parity-capture.sh --label v242_performance --out parity/v242/performance --settle 30
#       sh tools/snapshot-diff.sh parity/v241/performance/nodes.tsv parity/v242/performance/nodes.tsv docs/parity-exceptions.tsv
#   * 切换档位的动作由调用者完成（本脚本不读 Scene / 不改状态）：
#       --switch-cmd '<command>'  在 --settle 前执行（可选，如 ctl.sh 切档命令）
#   * 退出码: 0 成功；2 参数错误；3 环境不满足
set -u

LABEL=""
OUT="${PARITY_OUT:-}"
SETTLE=30
SWITCH_CMD=""
if [ -z "${OUT:-}" ]; then OUT="./parity-out"; fi

while [ $# -gt 0 ]; do
  case "$1" in
    --label) LABEL="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --settle) SETTLE="$2"; shift 2 ;;
    --switch-cmd) SWITCH_CMD="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0" 2>/dev/null; exit 0 ;;
    *) echo "parity-capture: unknown arg $1" >&2; exit 2 ;;
  esac
done
[ -n "$LABEL" ] || { echo "parity-capture: --label required" >&2; exit 2; }
case "$SETTLE" in ''|*[!0-9]*) echo "parity-capture: --settle must be an integer" >&2; exit 2 ;; esac

if [ "$(id -u 2>/dev/null || echo x)" != "0" ] && [ -z "${PARITY_TEST:-}" ]; then
  echo "parity-capture: 需要 root（真机请 su -c 执行）" >&2; exit 3
fi

ROOTS="${PARITY_ROOTS:-/sys /proc/sys /dev/cpuset}"
OUT=${OUT:-./parity-out}
mkdir -p "$OUT" || exit 3
NODES="$OUT/nodes.tsv"
META="$OUT/meta.txt"

# 采集前：可选的切换/等待（真机由调用者负责切到目标档位）
if [ -n "$SWITCH_CMD" ]; then
  eval "$SWITCH_CMD" || { echo "parity-capture: switch-cmd failed" >&2; exit 3; }
fi
if [ "$SETTLE" -gt 0 ] 2>/dev/null; then sleep "$SETTLE"; fi

HASH_CMD=""
if command -v sha256sum >/dev/null 2>&1; then HASH_CMD="sha256sum"
elif command -v busybox >/dev/null 2>&1 && busybox sha256sum /dev/null >/dev/null 2>&1; then HASH_CMD="busybox sha256sum"
fi
if [ -z "$HASH_CMD" ]; then echo "parity-capture: no sha256sum" >&2; exit 3; fi

TMP="$OUT/.nodes.tmp.$$"
: > "$TMP" || exit 3
COUNT=0
for r in $ROOTS; do
  [ -d "$r" ] || continue
  find "$r" -xdev -type f -readable 2>/dev/null | while IFS= read -r f; do
    # 只收字符设备/普通 sysfs 节点可读的文件；跳过二进制大文件（>1MB）和明显虚拟进程文件
    sz=$(wc -c < "$f" 2>/dev/null || echo 0)
    [ "${sz:-0}" -gt 1048576 ] && continue
    h=$($HASH_CMD "$f" 2>/dev/null | awk '{print $1}')
    [ -n "$h" ] || continue
    printf '%s\t%s\t%s\n' "$f" "$h" "$sz"
  done
done | LC_ALL=C sort -u >> "$TMP" || exit 3

# 去掉同一次采集中同名重复（sort -u 已做），统计并落盘
COUNT=$(wc -l < "$TMP" | awk '{print $1}')
mv "$TMP" "$NODES" || exit 3

{
  echo "label=$LABEL"
  echo "capture_time=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
  echo "fingerprint=$(getprop ro.build.fingerprint 2>/dev/null || echo unknown)"
  echo "model=$(getprop ro.product.model 2>/dev/null || echo unknown)"
  echo "roots=$ROOTS"
  echo "settle=$SETTLE"
  echo "node_count=$COUNT"
} > "$META"

echo "parity-capture: $LABEL -> $NODES ($COUNT nodes)"
exit 0
