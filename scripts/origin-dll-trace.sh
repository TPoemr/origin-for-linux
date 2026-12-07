#!/usr/bin/env bash
# origin-dll-trace.sh —— 记录 Origin 启动时每个 DLL 被加载了几次
#
# 用法:
#   bash ~/.local/bin/origin-dll-trace.sh
#
# 为什么: 内存探针显示
#     · 单一 [anon] 映射从 99 MiB 线性长到 5720 MiB (约 850 MiB/秒)
#     · DLL:vcruntime140_1.dll 的 Rss 从 1.2 涨到 47.6 MiB
#       (探针按文件名聚合, 所以这说明它被**反复加载**, 每次一个新 VMA)
#     · 每轮都出现新的一批 DLL: Outl.dll / OStrings.dll / mfc140u.dll /
#       opencv_videoio.dll / opencv_core.dll / crypt32.dll
# => 强烈指向「某个子系统被反复初始化」。
#    WINEDEBUG=+loaddll 会打印每次加载, 数一下次数即可确认。
set -uo pipefail

# 公共环境探测 (见 _neutron_env.sh)
source "$(dirname "$(readlink -f "$0")")/_neutron_env.sh"
prefix="$PREFIX_DIR"
winebin="$WIN_BIN"
lib32="$LIB32"
exe_dir="$prefix/drive_c/Program Files/OriginLab/Origin2025b"

out_dir="$HOME/.local/state/neutron-origin"
mkdir -p "$out_dir"
trace="$out_dir/loaddll-$(date +%Y%m%d-%H%M%S).log"

[[ -x "$winebin/wine" ]] || { echo "找不到 wine: $winebin/wine" >&2; exit 1; }
[[ -f "$exe_dir/Origin64.exe" ]] || { echo "找不到 Origin64.exe" >&2; exit 1; }

export WINEPREFIX="$prefix" WINEARCH=win64 DISPLAY="${DISPLAY:-:0}"
export WINESERVER="$winebin/wineserver" PATH="$winebin:$PATH"
# 与 origin2025b 保持一致 —— 之前这里写死 "mscoree,mshtml=" 会覆盖启动器的设置,
# 导致追踪到的现象与实际启动不符(踩过一次)。
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree=n,mshtml=b,vcruntime140=n,vcruntime140_1=n,vcruntime140_threads=n,msvcp140=n,msvcp140_1=n,msvcp140_2=n,msvcp140_atomic_wait=n,msvcp140_codecvt_ids=n,concrt140=n}"
export LD_LIBRARY_PATH="$lib32${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export WINEDEBUG="+loaddll"
# 与 origin2025b 保持一致: Wayland 会话下不设 DISPLAY
if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
    unset DISPLAY
    export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
else
    export DISPLAY="${DISPLAY:-:0}"
fi

echo "=== 启动 Origin 并记录 DLL 加载 ==="
echo "  日志: $trace"
echo "  (Origin 会在十几秒内被 OOM 杀掉, 属正常)"
echo

cd "$exe_dir" || exit 1
if [[ -x "$HOME/.local/bin/wine-nobus" ]]; then
    runner=("$HOME/.local/bin/wine-nobus" "$winebin/wine")
else
    runner=("$winebin/wine")
fi

# 后台跑, 让它自己撞上内存上限
( "${runner[@]}" Origin64.exe > "$trace" 2>&1 & )

# 等它被杀掉或超时
for i in $(seq 1 40); do
    pgrep -f "Origin64\.exe" >/dev/null 2>&1 || break
    sleep 1
done
sleep 2

size=$(du -h "$trace" 2>/dev/null | cut -f1)
echo "  日志大小: $size"
echo

if [[ ! -s "$trace" ]]; then
    echo "❌ 日志为空 —— WINEDEBUG 可能没生效"
    exit 1
fi

echo "=== 每个 DLL 被加载的次数 (前 30) ==="
echo "  格式: Loaded <路径> at <地址>: <类型>"
echo
# wine 的 loaddll 输出格式: 'Loaded L"<路径>" at <地址>: builtin'
RE='Loaded L"[^"]+\.dll" at [0-9a-f]+'
echo "=== 每个 DLL 被加载的次数 (前 30) ==="
grep -a -o -E "$RE" "$trace" 2>/dev/null \
    | awk '{print $2}' | sort | uniq -c | sort -rn | head -30 | while read -r n f; do
    printf "  %5d 次  %s\n" "$n" "$(basename "$f")"
done

echo
echo "=== 加载次数最多的 DLL (只算 >1 次的) ==="
grep -a -o -E "$RE" "$trace" 2>/dev/null \
    | awk '{print $2}' | sort | uniq -c | sort -rn | awk '$1>1' | head -20 | while read -r n f; do
    printf "  ⚠️  %5d 次  %s\n" "$n" "$(basename "$f")"
done

echo
echo "=== import_dll 失败统计 (最重要) ==="
grep -a -c "import_dll" "$trace" 2>/dev/null | sed 's/^/  总数: /'
grep -a -o -E 'Library [^ ]+ \(which is needed by' "$trace" 2>/dev/null \
    | sed 's/Library //; s/ (which is needed by//' | sort | uniq -c | sort -rn | head -10 | sed 's/^/    /'

echo
echo "=== 时间线: 前 40 次加载 ==="
grep -a -o -E "$RE" "$trace" 2>/dev/null | head -40 | awk '{print "  " $2}' | sed 's#.*[\\/]##'

echo
echo "=== 若同一 DLL 出现多次 = 反复初始化 ==="
echo "  把上面这段发我, 我能判断是哪个子系统在循环。"
echo "  完整日志: $trace"
