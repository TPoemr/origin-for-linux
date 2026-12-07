#!/usr/bin/env bash
# origin-fix-matrix4.sh —— 第四轮(最终): VC++ 必须走 builtin
#
# 用法:
#   bash ~/.local/bin/origin-fix-matrix4.sh
#
# ★ 前三轮的完整结论 ★
#   1) wine 的 ntdll **不含** api-ms-win-crt-* 的 API set 映射
#      -> 微软真品 vcruntime140.dll / msvcp140.dll 等永远加载失败
#   2) user.reg 里那批 `"*vcruntime140"="native,builtin"` 条目
#      **确实在生效**(wine 的 override 名匹配不吃前导 *, 但这些条目仍把
#      VC++ 指向了 native) -> 微软真品 -> 失败 -> 级联 -> Origin 反复重试
#      -> 堆 850 MiB/秒 -> OOM
#   3) wine builtin 的同名 DLL 依赖链干净:
#      vcruntime140.dll -> kernel32.dll, ntdll.dll, ucrtbase.dll
#      ucrtbase.dll    -> kernel32.dll, ntdll.dll
#      **完全不碰 api-ms-win-crt-***
#   4) 第三轮的健康检查(只设 env "mscoree=n,mshtml=b", 不改 user.reg)
#      Origin64.exe **启动了**, 但只加载了 3 个模块(OFFTW.dll、libfftw3-3.dll),
#      10141 个 import_dll 错误 —— 因为 user.reg 的 `*` 条目还在强制 native
#   5) 上一轮写的显式条目是 "native,builtin" —— native 优先, 等于没改!
#      **必须写 "builtin"**
#
# ★ 本轮指标 ★
#   关键健康指标 = **Origin 自己加载的模块数**(正常应几百个;
#   健康检查只加载了 3 个)。再加 import_dll 错误数 + 存活时长。
set -uo pipefail

prefix="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
runtime_ver="${NEUTRON_WINE_VERSION:-11.10-240}"
source "$(dirname "$(readlink -f "$0")")/../_neutron_env.sh"
neutron_root="$NEUTRON_ROOT"
winebin="$neutron_root/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/bin"
lib32="$neutron_root/lib32root/usr/lib32"
exe_dir="$prefix/drive_c/Program Files/OriginLab/Origin2025b"
work="$HOME/.local/state/neutron-origin"
mkdir -p "$work"

stamp=$(date +%m%d-%H%M%S)
BACKUP="$work/user.reg.bak-$stamp"
cp "$prefix/user.reg" "$BACKUP" || exit 1
echo "已备份 user.reg -> $BACKUP"
restore() { cp "$BACKUP" "$prefix/user.reg"; echo "已还原 user.reg"; }
trap 'echo; echo "=== 还原 ==="; restore' EXIT

# ---- user.reg 的 DllOverrides 操作 ----
# 模式1: 把所有 "*xxx"="native,builtin" 条目删除
strip_star_entries() {
    python3 - "$prefix/user.reg" <<'PYEOF'
import re, sys
p = sys.argv[1]
t = open(p, encoding='utf-8', errors='replace').read()
t2 = re.sub(r'"\*[A-Za-z0-9_]+"="[^"]*"\n', '', t)
open(p, 'w', encoding='utf-8', errors='replace').write(t2)
print("      (已删除 %d 条 * 前缀条目)" % (t.count('"*"') and len(re.findall(r'"\*[A-Za-z0-9_]+"="[^"]*"\n', t))))
PYEOF
}
# 模式2: 写入显式条目 (mode: builtin / native,builtin)
write_explicit() {
    local mode="$1"
    python3 - "$prefix/user.reg" "$mode" <<'PYEOF'
import re, sys
p, mode = sys.argv[1], sys.argv[2]
t = open(p, encoding='utf-8', errors='replace').read()
names = ["vcruntime140","vcruntime140_1","vcruntime140_threads",
         "msvcp140","msvcp140_1","msvcp140_2","msvcp140_atomic_wait",
         "msvcp140_codecvt_ids","concrt140","ucrtbase"]
extra = "\n".join('"%s"="%s"' % (k, mode) for k in names)
m = re.search(r'\[Software\\\\Wine\\\\DllOverrides\]', t)
if m:
    i = t.index('"', m.end())
    t = t[:i] + extra + "\n" + t[i:]
else:
    t += '\n[Software\\\\Wine\\\\DllOverrides]\n' + extra + '\n'
open(p, 'w', encoding='utf-8', errors='replace').write(t)
PYEOF
}

run_test() {
    local label="$1" overrides="$2"
    local log="$work/m4-$(date +%H%M%S)-$$.log"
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
    local alive="否" waited=0
    for i in $(seq 1 25); do
        pgrep -f "Origin64\.exe" >/dev/null 2>&1 || break
        waited=$i; sleep 1
    done
    [[ $waited -ge 20 ]] && alive="是(${waited}s)"
    pkill -f "Origin64\.exe" 2>/dev/null
    sleep 1

    local opid errs mods
    opid=$(grep -a -m1 "Origin64.exe" "$log" 2>/dev/null | cut -d: -f1)
    if [[ -n "$opid" ]]; then
        errs=$(grep -a "^$opid:" "$log" 2>/dev/null | grep -a -c "import_dll" || echo 0)
        mods=$(grep -a "^$opid:" "$log" 2>/dev/null | grep -a -c "Loaded L" || echo 0)
    else
        errs="未启动"; mods=0
    fi
    printf "  %-40s 错误: %-8s 模块: %-6s 存活: %s\n" "$label" "$errs" "$mods" "$alive"
    echo "        日志: $log"
    if [[ -n "$opid" && "$errs" != "0" && "$errs" != "未启动" ]]; then
        grep -a "^$opid:" "$log" | grep -a -o -E 'Library [^ ]+ \(which is needed by' | sed 's/Library //; s/ (which is needed by//' | sort | uniq -c | sort -rn | head -4 | sed 's/^/          /'
    fi
}

ENV_BASE="mscoree=n,mshtml=b"
ENV_NATIVE="mscoree=n,mshtml=b,vcruntime140=n,vcruntime140_1=n,msvcp140=n,msvcp140_1=n,concrt140=n,ucrtbase=n"

echo
echo "=== 第四轮矩阵 (VC++ 走 builtin) ==="

# A: 删掉 * 条目, 不加任何 VC++ 条目 (让 wine 用默认 builtin)
cp "$BACKUP" "$prefix/user.reg"; strip_star_entries
run_test "A 删 * 条目 + env 只有 mscoree=n" "$ENV_BASE"

# B: 删掉 * 条目 + 显式 "builtin" 条目
cp "$BACKUP" "$prefix/user.reg"; strip_star_entries; write_explicit "builtin"
run_test "B 删 * + 显式 builtin 条目" "$ENV_BASE"

# C: 保留 * 条目 + 显式 "builtin" 条目 (显式覆盖)
cp "$BACKUP" "$prefix/user.reg"; write_explicit "builtin"
run_test "C 保留 * + 显式 builtin 条目" "$ENV_BASE"

# D: 删掉 * 条目 + 显式 "builtin" + env 里也显式 =b
cp "$BACKUP" "$prefix/user.reg"; strip_star_entries; write_explicit "builtin"
run_test "D 删 * + 显式 builtin + env=b" \
  "mscoree=n,mshtml=b,vcruntime140=b,vcruntime140_1=b,vcruntime140_threads=b,msvcp140=b,msvcp140_1=b,msvcp140_2=b,msvcp140_atomic_wait=b,msvcp140_codecvt_ids=b,concrt140=b,ucrtbase=b"

# E: 对照 —— 保留 * 条目(native,builtin), env 只有 mscoree=n
cp "$BACKUP" "$prefix/user.reg"
run_test "E 对照: 原样 * 条目 + env mscoree=n" "$ENV_BASE"

echo
echo "=== 日志 ==="
ls -t "$work"/m4-*.log 2>/dev/null | head -6 | sed 's/^/  /'
