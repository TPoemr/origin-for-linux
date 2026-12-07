#!/usr/bin/env bash
# origin-fix-matrix3.sh —— 第三轮: 修正架构 + 只统计 Origin64.exe 自身的错误
#
# 用法:
#   bash ~/.local/bin/origin-fix-matrix3.sh
#
# ★ 前两轮的教训 ★
#   1) 上一轮 stage_builtin 对 system32 和 syswow64 用了**同一个** x86_64-windows
#      源目录 -> 把 64 位 PE 塞进 32 位目录 -> error c000007b
#      (STATUS_INVALID_IMAGE_FORMAT) -> user32/gdi32/sechost 连锁加载失败。
#      正确对应: system32 <- lib/wine/x86_64-windows, syswow64 <- lib/wine/i386-windows
#   2) 前两轮统计的 import_dll 错误里, 绝大多数来自 **wine 服务进程**
#      (PID 0180 = syswow64/start.exe), 不是 Origin 本体。
#      这轮只统计**加载了 Origin64.exe 的那个 PID** 的错误。
#
# ★ 依赖链(已核实) ★
#   wine builtin vcruntime140.dll -> kernel32.dll, ntdll.dll, ucrtbase.dll
#   wine builtin ucrtbase.dll    -> kernel32.dll, ntdll.dll
#   **完全不碰 api-ms-win-crt-*** —— 这就是它比微软真品强的地方
#   (微软真品 vcruntime140.dll 要 api-ms-win-crt-runtime/string/heap/stdio/convert-l1-1-0,
#    而 wine 的 ntdll 里根本没有这些 API set 映射 -> 永远加载失败)
set -uo pipefail

prefix="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
runtime_ver="${NEUTRON_WINE_VERSION:-11.10-240}"
source "$(dirname "$(readlink -f "$0")")/../_neutron_env.sh"
neutron_root="$NEUTRON_ROOT"
winebin="$neutron_root/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/bin"
lib32="$neutron_root/lib32root/usr/lib32"
exe_dir="$prefix/drive_c/Program Files/OriginLab/Origin2025b"
libwine="$neutron_root/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/lib/wine"
work="$HOME/.local/state/neutron-origin"
mkdir -p "$work"

stamp=$(date +%m%d-%H%M%S)
BACKUP="$work/user.reg.bak-$stamp"
sysbak="$work/sys32-bak-$stamp"
cp "$prefix/user.reg" "$BACKUP" || exit 1
mkdir -p "$sysbak"
for scope in system32 syswow64; do
    for f in vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
             msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
             msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll; do
        src="$prefix/drive_c/windows/$scope/$f"
        [[ -f "$src" ]] && cp "$src" "$sysbak/$scope-$f"
    done
done
echo "已备份 user.reg + system32/syswow64 的 VC++ 文件"

restore() {
    cp "$BACKUP" "$prefix/user.reg"
    for b in "$sysbak"/*; do
        [[ -f "$b" ]] || continue
        bn=$(basename "$b"); scope="${bn%%-*}"; fn="${bn#*-}"
        cp "$b" "$prefix/drive_c/windows/$scope/$fn" 2>/dev/null
    done
    for scope in system32 syswow64; do
        d="$prefix/drive_c/windows/$scope"
        for u in VCRUNTIME140.dll VCRUNTIME140_1.dll VCRUNTIME140_THREADS.dll \
                 MSVCP140.dll MSVCP140_1.dll MSVCP140_2.dll MSVCP140_ATOMIC_WAIT.dll \
                 MSVCP140_CODECVT_IDS.dll CONCRT140.dll; do
            [[ -L "$d/$u" ]] && rm -f "$d/$u"
        done
    done
    echo "已还原 user.reg 与 VC++ 文件"
}
trap 'echo; echo "=== 还原 ==="; restore' EXIT

write_explicit_overrides() {
    python3 - "$prefix/user.reg" <<'PYEOF'
import re, sys
p = sys.argv[1]
t = open(p, encoding='utf-8', errors='replace').read()
names = ["vcruntime140","vcruntime140_1","vcruntime140_threads",
         "msvcp140","msvcp140_1","msvcp140_2","msvcp140_atomic_wait",
         "msvcp140_codecvt_ids","concrt140","ucrtbase"]
extra = "\n".join('"%s"="native,builtin"' % k for k in names)
m = re.search(r'\[Software\\\\Wine\\\\DllOverrides\]', t)
if m:
    i = t.index('"', m.end())
    t = t[:i] + extra + "\n" + t[i:]
else:
    t += '\n[Software\\\\Wine\\\\DllOverrides]\n' + extra + '\n'
open(p, 'w', encoding='utf-8', errors='replace').write(t)
PYEOF
}

# ★ 架构正确的替换: system32 <- x86_64-windows, syswow64 <- i386-windows ★
stage_builtin() {
    local arch64="$libwine/x86_64-windows" arch32="$libwine/i386-windows"
    for f in "$@"; do
        for scope in system32 syswow64; do
            d="$prefix/drive_c/windows/$scope"
            [[ -d "$d" && -f "$d/$f" ]] || continue
            src="$arch64/$f"; [[ "$scope" == "syswow64" ]] && src="$arch32/$f"
            [[ -f "$src" ]] || { echo "      (缺 $scope/$f 的 builtin)"; continue; }
            cp "$src" "$d/$f" && echo "      $scope/$f <- $(basename "$(dirname "$src")")"
        done
    done
}

run_test() {
    local label="$1" overrides="$2"
    local log="$work/m3-$(date +%H%M%S)-$$.log"
    export WINEPREFIX="$prefix" WINEARCH=win64 DISPLAY="${DISPLAY:-:0}"
    export WINESERVER="$winebin/wineserver" PATH="$winebin:$PATH"
    export LD_LIBRARY_PATH="$lib32${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export WINEDEBUG="+loaddll"
    export WINEDLLOVERRIDES="$overrides"
    if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
        unset DISPLAY; export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
    else
        export DISPLAY="${DISPLAY:-:0}"
    fi
    cd "$exe_dir" || return 1
    if [[ -x "$HOME/.local/bin/wine-nobus" ]]; then
        ("$HOME/.local/bin/wine-nobus" "$winebin/wine" Origin64.exe > "$log" 2>&1 &)
    else
        ("$winebin/wine" Origin64.exe > "$log" 2>&1 &)
    fi
    # 等待循环: 进程提前消失 = 崩了/被 OOM 杀了; 跑满 25 秒 = 还活着
    local alive="否" waited=0
    for i in $(seq 1 25); do
        pgrep -f "Origin64\.exe" >/dev/null 2>&1 || break
        waited=$i; sleep 1
    done
    [[ $waited -ge 20 ]] && alive="是(撑过 ${waited}s)"
    pkill -f "Origin64\.exe" 2>/dev/null
    sleep 1

    # 只统计加载了 Origin64.exe 的那个 PID 的错误
    local opid errs
    opid=$(grep -a -o -E '^[0-9a-f]{4}:trace:loaddll:build_module Loaded L"C:\\\\Program Files\\\\OriginLab\\\\Origin2025b\\\\Origin64.exe"' "$log" 2>/dev/null | head -1 | cut -d: -f1)
    if [[ -n "$opid" ]]; then
        errs=$(grep -a "^$opid:" "$log" 2>/dev/null | grep -a -c "import_dll" || echo 0)
    else
        errs="(Origin64.exe 未启动)"
    fi
    printf "  %-42s 自身错误: %-8s 存活: %s\n" "$label" "$errs" "$alive"
    echo "        日志: $log"
    if [[ -n "$opid" && "$errs" != "0" && "$errs" != "(Origin64.exe 未启动)" ]]; then
        grep -a "^$opid:" "$log" | grep -a -o -E 'Library [^ ]+ \(which is needed by' | sed 's/Library //; s/ (which is needed by//' | sort | uniq -c | sort -rn | head -5 | sed 's/^/          /'
    fi
}

NATIVE_OV="mscoree=n,mshtml=b,vcruntime140=n,vcruntime140_1=n,vcruntime140_threads=n,msvcp140=n,msvcp140_1=n,msvcp140_2=n,msvcp140_atomic_wait=n,msvcp140_codecvt_ids=n,concrt140=n,ucrtbase=n"
BUILTIN_OV="mscoree=n,mshtml=b,vcruntime140=b,vcruntime140_1=b,vcruntime140_threads=b,msvcp140=b,msvcp140_1=b,msvcp140_2=b,msvcp140_atomic_wait=b,msvcp140_codecvt_ids=b,concrt140=b,ucrtbase=b"

echo
echo "=== 第三轮矩阵 (架构已修正) ==="

# ---- 健康检查: wine 服务进程能不能起来 (Origin 启动的前提) ----
echo "--- 健康检查: wine 服务进程 ---"
cp "$BACKUP" "$prefix/user.reg"
_hl="$work/m3-health-$$.log"
export WINEPREFIX="$prefix" WINEARCH=win64 DISPLAY="${DISPLAY:-:0}"
export WINESERVER="$winebin/wineserver" PATH="$winebin:$PATH"
export LD_LIBRARY_PATH="$lib32${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export WINEDEBUG="+loaddll"
export WINEDLLOVERRIDES="mscoree=n,mshtml=b"
if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
    unset DISPLAY; export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
else
    export DISPLAY="${DISPLAY:-:0}"
fi
cd "$exe_dir" || exit 1
if [[ -x "$HOME/.local/bin/wine-nobus" ]]; then
    ("$HOME/.local/bin/wine-nobus" "$winebin/wine" Origin64.exe > "$_hl" 2>&1 &)
else
    ("$winebin/wine" Origin64.exe > "$_hl" 2>&1 &)
fi
sleep 12
pkill -f "Origin64\.exe" 2>/dev/null
sleep 1
_hp=$(grep -a -m1 "Origin64.exe" "$_hl" 2>/dev/null | cut -d: -f1)
echo "  Origin64.exe 启动: $([[ -n "$_hp" ]] && echo "✅ (PID $_hp)" || echo "❌ 没启动")"
echo "  日志: $_hl"
echo

cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
              msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
              msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll
run_test "10 全换(含 ucrtbase) + =n" "$NATIVE_OV"

cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
              msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
              msvcp140_codecvt_ids.dll concrt140.dll
run_test "11 VC++ 全换(ucrtbase 不动) + =n" "$NATIVE_OV"

cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
              msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
              msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll
run_test "12 全换 + =b (builtin 模式)" "$BUILTIN_OV"

cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
run_test "13 只换显式 override (对照)" "$NATIVE_OV"

# ---- 14/15: 只动 system32 (64 位), syswow64 完全不碰 ----
cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
for f in vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
         msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
         msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll; do
    d="$prefix/drive_c/windows/system32"
    [[ -f "$d/$f" && -f "$libwine/x86_64-windows/$f" ]] && cp "$libwine/x86_64-windows/$f" "$d/$f"
done
echo "      (只换了 system32 的 64 位版本, syswow64 未动)"
run_test "14 只换 system32(64位) + =n" "$NATIVE_OV"

cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
for f in vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
         msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
         msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll; do
    d="$prefix/drive_c/windows/system32"
    [[ -f "$d/$f" && -f "$libwine/x86_64-windows/$f" ]] && cp "$libwine/x86_64-windows/$f" "$d/$f"
done
run_test "15 只换 system32(64位) + =b" "$BUILTIN_OV"

echo
echo "=== 日志 ==="
ls -t "$work"/m3-*.log 2>/dev/null | head -5 | sed 's/^/  /'
