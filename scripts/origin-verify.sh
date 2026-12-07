#!/usr/bin/env bash
# origin-verify.sh —— 一次性验证 Origin 的 DLL 加载与内存状况
#
# 用法:
#   bash ~/.local/bin/origin-verify.sh
#
# 跑一次, 给出结论:
#   · Origin64.exe 是否启动
#   · 加载了多少模块 (关键健康指标: 正常应几百个)
#   · import_dll 错误数 + Top 错误
#   · VC++ / api-ms-win-crt 是否加载成功
#   · 内存峰值
#
# ★ 必须在真实桌面终端跑 (沙箱/PID namespace 里跑不了 wine) ★
set -uo pipefail

# 公共环境探测 (见 _neutron_env.sh)
source "$(dirname "$(readlink -f "$0")")/_neutron_env.sh"
prefix="$PREFIX_DIR"
winebin="$WIN_BIN"
lib32="$LIB32"
exe_dir="$prefix/drive_c/Program Files/OriginLab/Origin2025b"
work="$HOME/.local/state/neutron-origin"
mkdir -p "$work"

log="$work/verify-$(date +%H%M%S).log"

echo "=== 前置检查 ==="
echo "  prefix : $prefix"
for f in api-ms-win-crt-runtime-l1-1-0.dll api-ms-win-crt-stdio-l1-1-0.dll \
         api-ms-win-crt-heap-l1-1-0.dll api-ms-win-crt-string-l1-1-0.dll \
         api-ms-win-crt-locale-l1-1-0.dll api-ms-win-crt-math-l1-1-0.dll \
         api-ms-win-crt-multibyte-l1-1-0.dll api-ms-win-crt-convert-l1-1-0.dll \
         api-ms-win-crt-time-l1-1-0.dll api-ms-win-crt-filesystem-l1-1-0.dll \
         api-ms-win-crt-environment-l1-1-0.dll api-ms-win-crt-process-l1-1-0.dll \
         api-ms-win-crt-utility-l1-1-0.dll api-ms-win-crt-conio-l1-1-0.dll; do
    [[ -f "$prefix/drive_c/windows/system32/$f" ]] || echo "  ❌ 缺 $f"
done
echo "  转发器: $(ls "$prefix/drive_c/windows/system32" 2>/dev/null | grep -c '^api-ms-win-crt') 个 (system32)"
echo "  日志  : $log"
echo

export WINEPREFIX="$prefix" WINEARCH=win64 WINEDEBUG="+loaddll"
export WINESERVER="$winebin/wineserver" PATH="$winebin:$PATH"
export LD_LIBRARY_PATH="$lib32${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree=n,mshtml=b}"
if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
    unset DISPLAY; export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
else
    export DISPLAY="${DISPLAY:-:0}"
fi

echo "=== 启动 Origin (最多 30 秒) ==="
cd "$exe_dir" || exit 1
if [[ -x "$HOME/.local/bin/wine-nobus" ]]; then
    ("$HOME/.local/bin/wine-nobus" "$winebin/wine" Origin64.exe > "$log" 2>&1 &)
else
    ("$winebin/wine" Origin64.exe > "$log" 2>&1 &)
fi

peak=0
for i in $(seq 1 30); do
    pgrep -f "Origin64\.exe" >/dev/null 2>&1 || break
    p=$(ps -eo rss,comm --no-headers 2>/dev/null | awk '$2 ~ /Origin64/ {print $1}' | sort -rn | head -1)
    [[ -n "$p" ]] && [[ "$p" -gt "$peak" ]] && peak=$p
    sleep 1
done
pkill -f "Origin64\.exe" 2>/dev/null
sleep 2

echo
echo "════════════════════════════════════════════"
echo " 结果"
echo "════════════════════════════════════════════"
opid=$(grep -a -m1 "Origin64.exe" "$log" 2>/dev/null | cut -d: -f1)
if [[ -z "$opid" ]]; then
    echo "  ❌ Origin64.exe 根本没启动"
    echo "     日志只有 $(wc -l < "$log" 2>/dev/null) 行 —— 看看是不是 wine 服务没起来"
    echo "     日志: $log"
else
    errs=$(grep -a "^$opid:" "$log" | grep -a -c "import_dll" 2>/dev/null | head -1 | tr -d '[:space:]')
    [[ -z "$errs" ]] && errs=0
    mods=$(grep -a "^$opid:" "$log" | grep -a -c "Loaded L" 2>/dev/null | head -1 | tr -d '[:space:]')
    [[ -z "$mods" ]] && mods=0
    echo "  Origin64.exe PID : $opid"
    echo "  加载的模块数     : $mods    (正常应几百; <50 说明仍卡在依赖加载)"
    echo "  import_dll 错误  : $errs"
    echo "  内存峰值         : $((peak/1024)) MiB"
    echo
    echo "  ── VC++ / api-ms 加载情况 ──"
    for d in msvcp140.dll vcruntime140.dll ucrtbase.dll \
             api-ms-win-crt-runtime-l1-1-0.dll api-ms-win-crt-stdio-l1-1-0.dll; do
        # ★ 必须用 -i: wine 日志记的是 Windows 侧的实际文件名(大写 MSVCP140.dll),
        #   而这里的检查列表是小写 -> 大小写敏感的 grep 会漏掉, 误报成 ❌。
        n=$(grep -a "^$opid:" "$log" | grep -a -ic "Loaded.*$d" 2>/dev/null | head -1 | tr -d '[:space:]')
        [[ -z "$n" ]] && n=0
        if [[ "$n" =~ ^[0-9]+$ ]] && [[ "$n" -gt 0 ]]; then echo "     ✅ $d"; else echo "     ❌ $d"; fi
    done
    echo
    if [[ "$errs" -gt 0 ]]; then
        echo "  ── 残余错误 Top ──"
        grep -a "^$opid:" "$log" | grep -a -o -E 'Library [^ ]+ \(which is needed by' \
            | sed 's/Library //; s/ (which is needed by//' | sort | uniq -c | sort -rn | head -8 | sed 's/^/     /'
        echo
        echo "  ── 其它错误样本 ──"
        grep -a "^$opid:" "$log" | grep -a -E "err:|fixme:" | grep -av "import_dll" | head -6 | cut -c1-150 | sed 's/^/     /'
    fi
fi
echo
echo "  完整日志: $log"
