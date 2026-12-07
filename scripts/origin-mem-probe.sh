#!/usr/bin/env bash
# origin-mem-probe.sh —— 定位 Origin 启动时是什么在吃内存
#
# 用法:
#   bash ~/.local/bin/origin-mem-probe.sh              # 采样并启动 Origin
#   bash ~/.local/bin/origin-mem-probe.sh --no-launch  # 只分析现有进程
#   bash ~/.local/bin/origin-mem-probe.sh --pid <PID>  # 采样指定进程
#
# 2026-12-07 实测: Origin 的 RSS 以约 800 MiB/秒 线性增长, 8 秒到 5.5 GiB 被杀。
#   第一版探针按 "增长 > 2 MB" 过滤, 结果一行都没输出 ——
#   说明增长**分散在很多个映射里, 每个都不到 2 MB**。
#   => 这版: 不设阈值, 直接列增长 top 8; 并做总量校验
#      (采样总和 vs VmRSS), 避免解析出错时给出假结论。
set -uo pipefail

prefix="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
out_dir="$HOME/.local/state/neutron-origin"
mkdir -p "$out_dir"

launch=1
pid_arg=""
case "${1:-}" in
    --no-launch) launch=0 ;;
    --pid) pid_arg="${2:-}"; launch=0 ;;
esac

# ---------- 采样: 输出 "KB<TAB>key" 列表 ----------
sample() {
    python3 - "$1" <<'PYEOF'
import sys, re, collections
agg = collections.Counter()
cur = None
try:
    with open(f"/proc/{sys.argv[1]}/smaps", encoding='utf-8', errors='replace') as f:
        for line in f:
            m = re.match(r'^([0-9a-f]+)-([0-9a-f]+) (\S+) (\S+) (\S+) (\S+)\s*(.*)$', line)
            if m:
                path = m.group(7).strip()
                if not path:
                    key = '[anon]'
                elif path.startswith('['):
                    key = path
                elif '/dev/dri' in path:
                    key = '/dev/dri/*'
                elif '.dll' in path.lower() or '.so' in path.lower():
                    key = 'DLL:' + path.rsplit('/', 1)[-1]
                elif path.startswith('/'):
                    key = 'FILE:' + path.rsplit('/', 1)[-1]
                else:
                    key = path
                cur = key
                continue
            if line.startswith('Rss:') and cur:
                agg[cur] += int(line.split()[1])
except OSError as e:
    print(f"ERR:{e}", file=sys.stderr)
for k, v in agg.items():
    print(f"{v}\t{k}")
PYEOF
}

total_of() { awk '{s+=$1} END{print s+0}' 2>/dev/null; }

if [[ -n "$pid_arg" ]]; then
    pid="$pid_arg"
else
    if [[ $launch -eq 1 ]]; then
        echo "=== 启动 Origin (内存上限 ${ORIGIN_MEM_MAX:-6G}) ==="
        ( ORIGIN_MEM_MAX="${ORIGIN_MEM_MAX:-6G}" "$HOME/.local/bin/origin2025b" >/dev/null 2>&1 & )
        sleep 1
    fi
    echo "等待 Origin64.exe 出现..."
    pid=""
    for i in $(seq 1 40); do
        pid=$(pgrep -f "Origin64\.exe" 2>/dev/null | head -1)
        [[ -n "$pid" ]] && break
        sleep 0.3
    done
    if [[ -z "$pid" ]]; then
        echo "❌ 没找到 Origin64.exe 进程" >&2
        exit 1
    fi
fi
echo "PID: $pid"
echo

echo "=== 采样中 (每秒一次) ==="
prev=""
prev_rss=0
for i in $(seq 1 30); do
    [[ -r /proc/$pid/status ]] || { echo "  [$i] 进程已退出"; break; }
    rss=$(awk '/^VmRSS/{print $2}' /proc/$pid/status 2>/dev/null)
    cur=$(sample "$pid" 2>/dev/null)
    tot=$(printf '%s\n' "$cur" | total_of)
    if [[ -n "$cur" ]]; then
        echo "  [$i] VmRSS=$((rss/1024)) MiB   采样总和=$((tot/1024)) MiB   映射数=$(printf '%s\n' "$cur" | wc -l)"
        out=$(python3 - "$prev" "$cur" <<'PYEOF'
import sys
def parse(s):
    d = {}
    for line in (s or '').split('\n'):
        if '\t' in line:
            v, k = line.split('\t', 1)      # sample 输出的是 "值\t键"
            try: d[k] = int(v)
            except ValueError: pass
    return d
a, b = parse(sys.argv[1]), parse(sys.argv[2])
items = [(b.get(k,0)-a.get(k,0), k) for k in set(a)|set(b)]
items = [(d,k) for d,k in items if d > 0]
items.sort(reverse=True)
if not items:
    print("      (无增长)")
for d, k in items[:8]:
    print(f"      +{d//1024:>6} MiB  {k[:64]}")
PYEOF
)
        echo "$out"
        # 同时打印当前最大的几个映射 —— 进程随时可能被杀, 死了也要留下快照
        printf '%s\n' "$cur" | sort -rn | head -4 | while IFS=$'\t' read -r kb k; do
            printf "        当前最大: %8.1f MiB  %s\n" "$(awk "BEGIN{print $kb/1024}")" "${k:0:52}"
        done
    else
        echo "  [$i] VmRSS=$((rss/1024)) MiB   (smaps 读取失败)"
    fi
    prev="$cur"; prev_rss="$rss"
    sleep 1
done

echo
echo "=== 最终最大的映射 (前 10) ==="
if [[ -r /proc/$pid/smaps ]]; then
    sample "$pid" 2>/dev/null | sort -rn | head -10 | while IFS=$'\t' read -r kb k; do
        printf "    %7.1f MiB  %s\n" "$(awk "BEGIN{print $kb/1024}")" "${k:0:60}"
    done
else
    echo "  进程已退出"
fi
echo
echo "=== 怎么读 ==="
echo "  · 增长项全是 [anon]  -> 进程自己在堆上分配(循环 malloc 或帧缓冲泄漏)"
echo "  · 增长项是某个 DLL    -> 该模块的数据段在涨"
echo "  · 增长项是 /dev/dri/* -> GPU 缓冲映射在涨(渲染路径)"
echo "  · 采样总和 << VmRSS  -> smaps 读不全, 换用 maps+statm 交叉验证"
