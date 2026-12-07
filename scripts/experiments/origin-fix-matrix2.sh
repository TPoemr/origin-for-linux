#!/usr/bin/env bash
# origin-fix-matrix2.sh —— 第二轮: 用 wine builtin 的 VC++ 替换微软真品
#
# 用法:
#   bash ~/.local/bin/origin-fix-matrix2.sh
#
# ★ 已确认的根因 ★
#   wine 的 ntdll **不含** api-ms-win-crt-* 的 API set 映射(0 次出现,
#   api-ms-win-core 同样 0 次 —— 这就是 Neutron 要做精简版 ucrtbase 的原因)。
#   而 prefix 里的微软真品 vcruntime140.dll / msvcp140.dll / msvcp140_1.dll /
#   concrt140.dll / msvcp140_atomic_wait.dll 的 import 表要 api-ms-win-crt-*,
#   => 永远加载失败 -> 级联 -> Origin 反复重试 -> 堆 850 MiB/秒 -> OOM。
#
#   而 wine builtin 的同名 DLL 是 PE 格式("PE32+ for WINE (DLL)"),
#   它的 PE import 表只依赖 kernel32.dll, 不碰 api-ms-win-crt-*。
#
# ★ 第一轮矩阵已确认 ★
#   把 user.reg 里的 "*vcruntime140" 等通配条目换成**显式**条目,
#   import_dll 错误从 14870 降到 1652(降 89%) —— 说明 "*xxx" 在 wine 里
#   根本不匹配任何 DLL 名, 显式条目才生效。
#
# ★ 本轮测什么 ★
#   5: 显式条目 + 用 wine builtin 的 PE 覆盖所有 VC++ (含 ucrtbase)
#   6: 显式条目 + 用 wine builtin 的 PE 覆盖 VC++ (ucrtbase 保持精简版)
#   7: 显式条目 + 只换 vcruntime140 系列(msvcp 系列保留微软真品)
#   8: 显式条目 + 内置 VC++ 全走 builtin(=b) 但同时把 PE 文件换掉
set -uo pipefail

prefix="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
runtime_ver="${NEUTRON_WINE_VERSION:-11.10-240}"
source "$(dirname "$(readlink -f "$0")")/../_neutron_env.sh"
neutron_root="$NEUTRON_ROOT"
winebin="$neutron_root/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/bin"
lib32="$neutron_root/lib32root/usr/lib32"
exe_dir="$prefix/drive_c/Program Files/OriginLab/Origin2025b"
builtin="$neutron_root/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/lib/wine/x86_64-windows"
work="$HOME/.local/state/neutron-origin"
mkdir -p "$work"

stamp=$(date +%m%d-%H%M%S)
BACKUP="$work/user.reg.bak-$stamp"
sysbak="$work/sys32-bak-$stamp"
cp "$prefix/user.reg" "$BACKUP" || exit 1
echo "已备份 user.reg -> $BACKUP"

# system32 里 VC++ 相关文件的备份
mkdir -p "$sysbak"
for f in vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
         msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
         msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll; do
    for scope in system32 syswow64; do
        src="$prefix/drive_c/windows/$scope/$f"
        [[ -f "$src" ]] && cp "$src" "$sysbak/$scope-$f"
    done
done

restore() {
    cp "$BACKUP" "$prefix/user.reg"
    for b in "$sysbak"/*; do
        [[ -f "$b" ]] || continue
        bn=$(basename "$b"); scope="${bn%%-*}"; fn="${bn#*-}"
        cp "$b" "$prefix/drive_c/windows/$scope/$fn" 2>/dev/null
    done
    # 清理可能新建的大写硬链接
    for scope in system32 syswow64; do
        d="$prefix/drive_c/windows/$scope"
        for u in VCRUNTIME140.dll VCRUNTIME140_1.dll VCRUNTIME140_THREADS.dll \
                 MSVCP140.dll MSVCP140_1.dll MSVCP140_2.dll MSVCP140_ATOMIC_WAIT.dll \
                 MSVCP140_CODECVT_IDS.dll CONCRT140.dll; do
            [[ -L "$d/$u" ]] && rm -f "$d/$u"
        done
    done
    echo "已还原 user.reg 与 system32"
}
trap 'echo; echo "=== 还原 ==="; restore' EXIT

# 写显式 DllOverrides 条目
write_explicit_overrides() {
    python3 - "$prefix/user.reg" <<'PYEOF'
import re, sys
p = sys.argv[1]
t = open(p, encoding='utf-8', errors='replace').read()
explicit = ["vcruntime140","vcruntime140_1","vcruntime140_threads",
            "msvcp140","msvcp140_1","msvcp140_2","msvcp140_atomic_wait",
            "msvcp140_codecvt_ids","concrt140","ucrtbase"]
extra = "\n".join('"%s"="native,builtin"' % k for k in explicit)
m = re.search(r'\[Software\\\\Wine\\\\DllOverrides\]', t)
if m:
    # 插到该段的开头(第一个 " 之后)
    i = t.index('"', m.end())
    t = t[:i] + extra + "\n" + t[i:]
else:
    t += '\n[Software\\\\Wine\\\\DllOverrides]\n' + extra + '\n'
open(p, 'w', encoding='utf-8', errors='replace').write(t)
PYEOF
}

# 用 wine builtin 的 PE 覆盖 prefix 里的文件
stage_builtin() {
    for f in "$@"; do
        [[ -f "$builtin/$f" ]] || continue
        for scope in system32 syswow64; do
            d="$prefix/drive_c/windows/$scope"
            [[ -d "$d" ]] || continue
            [[ -f "$d/$f" ]] || continue
            cp "$builtin/$f" "$d/$f" && echo "      换 $scope/$f <- wine builtin"
        done
    done
}

run_test() {
    local label="$1" overrides="$2"
    local log="$work/m2-$(date +%H%M%S)-$$.log"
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
    for i in $(seq 1 25); do
        pgrep -f "Origin64\.exe" >/dev/null 2>&1 || break
        sleep 1
    done
    sleep 2
    pkill -f "Origin64\.exe" 2>/dev/null
    sleep 1
    local errs loaded
    errs=$(grep -a -c "import_dll" "$log" 2>/dev/null || echo 0)
    loaded=$(grep -a -c 'Loaded L"C:\\\\windows\\\\system32\\\\msvcp140.dll"' "$log" 2>/dev/null || echo 0)
    printf "  %-40s import_dll: %-7s  msvcp140 加载: %s\n" "$label" "$errs" "$loaded"
    if [[ "$errs" -gt 0 ]]; then
        grep -a -o -E 'Library [^ ]+ \(which is needed by' "$log" | sed 's/Library //; s/ (which is needed by//' | sort | uniq -c | sort -rn | head -3 | sed 's/^/        /'
    fi
    echo "        日志: $log"
}

NATIVE_OV="mscoree=n,mshtml=b,vcruntime140=n,vcruntime140_1=n,vcruntime140_threads=n,msvcp140=n,msvcp140_1=n,msvcp140_2=n,msvcp140_atomic_wait=n,msvcp140_codecvt_ids=n,concrt140=n,ucrtbase=n"

echo
echo "=== 第二轮矩阵 ==="

# ---- 5: 显式条目 + builtin PE 全换 (含 ucrtbase) ----
cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
              msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
              msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll
run_test "5 显式 + builtin PE 全换(含 ucrtbase)" "$NATIVE_OV"

# ---- 6: 显式条目 + builtin PE 换 VC++, ucrtbase 保持精简版 ----
cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
              msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
              msvcp140_codecvt_ids.dll concrt140.dll
run_test "6 显式 + builtin PE 换 VC++(ucrtbase 不动)" "$NATIVE_OV"

# ---- 7: 只换 vcruntime140 系列 ----
cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll
run_test "7 显式 + 只换 vcruntime140 系列" "$NATIVE_OV"

# ---- 8: 显式条目 + PE 全换 + VC++ 走 builtin(=b) ----
cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll vcruntime140_1.dll vcruntime140_threads.dll \
              msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll \
              msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll
run_test "8 显式 + builtin PE 全换 + =b" \
  "mscoree=n,mshtml=b,vcruntime140=b,vcruntime140_1=b,vcruntime140_threads=b,msvcp140=b,msvcp140_1=b,msvcp140_2=b,msvcp140_atomic_wait=b,msvcp140_codecvt_ids=b,concrt140=b,ucrtbase=b"

# ---- 9: 显式条目 + 不换 PE, 但把微软真品的 api-ms-win-crt 依赖删掉? (不可能, 跳过) ----
# 改为: 显式条目 + 只把 vcruntime140.dll 换成 builtin (最小改动)
cp "$BACKUP" "$prefix/user.reg"; write_explicit_overrides
stage_builtin vcruntime140.dll
run_test "9 显式 + 只换 vcruntime140.dll" "$NATIVE_OV"

echo
echo "=== 日志 ==="
ls -t "$work"/m2-*.log 2>/dev/null | head -6 | sed 's/^/  /'
