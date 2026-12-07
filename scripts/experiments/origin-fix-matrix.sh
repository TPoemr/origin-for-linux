#!/usr/bin/env bash
# origin-fix-matrix.sh —— 自动试验 Origin 启动失败的候选修复, 报告哪个有效
#
# 用法:
#   bash ~/.local/bin/origin-fix-matrix.sh
#
# 每次试验: 打补丁 -> 跑一次 Origin (带 WINEDEBUG=+loaddll) -> 数 import_dll 错误
# 全部在 user.reg / system32 上做, 每次都从备份还原, 最后自动还原。
#
# 已知的基线 (修复前):
#     import_dll 错误 16494 次, 其中
#       vcruntime140.dll (needed by VCRUNTIME140_1.dll) not found   x4123
#       VCRUNTIME140.dll (needed by MSVCP140.dll)         not found   x1556
#     根因: 微软真品 vcruntime140.dll import 的是 api-ms-win-crt-*.dll,
#           prefix 里没有这些 API set 转发器 -> 加载失败 -> 级联。
#           而 wine 的 builtin vcruntime140.dll 自带实现, 不需要 API set。
set -uo pipefail

prefix="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
runtime_ver="${NEUTRON_WINE_VERSION:-11.10-240}"
source "$(dirname "$(readlink -f "$0")")/../_neutron_env.sh"
neutron_root="$NEUTRON_ROOT"
winebin="$neutron_root/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/bin"
lib32="$neutron_root/lib32root/usr/lib32"
exe_dir="$prefix/drive_c/Program Files/OriginLab/Origin2025b"
sys32="$prefix/drive_c/windows/system32"
work="$HOME/.local/state/neutron-origin"

mkdir -p "$work"
BACKUP="$work/user.reg.bak-$(date +%m%d-%H%M%S)"
cp "$prefix/user.reg" "$BACKUP" && echo "已备份 user.reg -> $BACKUP"

restore() {
    cp "$BACKUP" "$prefix/user.reg" && echo "已还原 user.reg"
}
trap 'echo; echo "=== 还原 ==="; restore' EXIT

run_test() {
    local label="$1" overrides="$2"
    local log="$work/matrix-$(date +%H%M%S).log"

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
    # 等它被 OOM 杀掉或超时
    for i in $(seq 1 25); do
        pgrep -f "Origin64\.exe" >/dev/null 2>&1 || break
        sleep 1
    done
    sleep 2
    pkill -f "Origin64\.exe" 2>/dev/null
    sleep 1

    local errs
    errs=$(grep -a -c "import_dll" "$log" 2>/dev/null || echo 0)
    local loaded
    loaded=$(grep -a -c 'Loaded L"C:\\\\windows\\\\system32\\\\MSVCP140.dll"' "$log" 2>/dev/null || echo 0)
    printf "  %-38s import_dll 错误: %-7s  MSVCP140 加载: %s\n" "$label" "$errs" "$loaded"
    [[ "$errs" -gt 0 ]] && grep -a -o -E 'Library [^ ]+ \(which is needed by' "$log" | sed 's/Library //; s/ (which is needed by//' | sort | uniq -c | sort -rn | head -4 | sed 's/^/        /'
    return 0
}

echo
echo "=== 试验矩阵 ==="

# ---- 0. 基线 ----
run_test "0 基线 (当前状态)" "mscoree,mshtml="

# ---- 1. 全部 VC++ 走 builtin ----
# wine 的 builtin vcruntime140.dll 自带实现, 不 import api-ms-win-crt-*,
# 绕开 prefix 里缺失的 API set 转发器。
run_test "1 VC++ 全部 builtin" \
  "mscoree=n,mshtml=b,vcruntime140=b,vcruntime140_1=b,vcruntime140_threads=b,msvcp140=b,msvcp140_1=b,msvcp140_2=b,msvcp140_atomic_wait=b,concrt140=b,ucrtbase=b"

# ---- 2. VC++ 全部 native + 显式(无 * 前缀) ----
# 注册表里的 "*vcruntime140" 是通配写法; 换成逐个显式列出更稳。
python3 - "$prefix/user.reg" <<'PYEOF'
import re, sys
p = sys.argv[1]
t = open(p, encoding='utf-8', errors='replace').read()
explicit = {
    "vcruntime140": "native,builtin",
    "vcruntime140_1": "native,builtin",
    "vcruntime140_threads": "native,builtin",
    "msvcp140": "native,builtin",
    "msvcp140_1": "native,builtin",
    "msvcp140_2": "native,builtin",
    "msvcp140_atomic_wait": "native,builtin",
    "msvcp140_codecvt_ids": "native,builtin",
    "concrt140": "native,builtin",
    "ucrtbase": "native,builtin",
}
def repl(m):
    lines = [m.group(0)]
    for k, v in explicit.items():
        lines.append('"%s"="%s"' % (k, v))
    return "\n".join(lines)
t2 = re.sub(r'"\*vcruntime140"="native,builtin"', repl, t, count=1)
open(p, 'w', encoding='utf-8', errors='replace').write(t2)
print("  (已把 * 前缀条目换成显式条目)")
PYEOF
run_test "2 显式 native override" \
  "mscoree=n,mshtml=b,vcruntime140=n,vcruntime140_1=n,msvcp140=n,msvcp140_1=n,concrt140=n"

# ---- 3. 移走 apisetschema.dll ----
# 若 prefix 里的原生 apisetschema.dll 抢占了 wine 内建的 API set 表,
# 移走后 wine 会用它自己的硬编码表 -> api-ms-win-crt-* 能解析。
cp "$BACKUP" "$prefix/user.reg"
if [[ -f "$sys32/apisetschema.dll" ]]; then
    mv "$sys32/apisetschema.dll" "$work/apisetschema.dll.saved"
    run_test "3 移走 apisetschema.dll" "mscoree=n,mshtml=b,vcruntime140=n,vcruntime140_1=n,msvcp140=n,msvcp140_1=n,concrt140=n"
    mv "$work/apisetschema.dll.saved" "$sys32/apisetschema.dll"
else
    echo "  (无 apisetschema.dll, 跳过)"
fi

# ---- 4. builtin VC++ + 移走 apisetschema (组合) ----
cp "$BACKUP" "$prefix/user.reg"
if [[ -f "$sys32/apisetschema.dll" ]]; then
    mv "$sys32/apisetschema.dll" "$work/apisetschema.dll.saved"
    run_test "4 builtin VC++ + 无 apisetschema" \
      "mscoree=n,mshtml=b,vcruntime140=b,vcruntime140_1=b,msvcp140=b,msvcp140_1=b,concrt140=b"
    mv "$work/apisetschema.dll.saved" "$sys32/apisetschema.dll"
fi

echo
echo "=== 结论解读 ==="
echo "  import_dll 错误降到 0 的那一个 = 有效修复"
echo "  (基线约 16494 次)"
echo
echo "  日志在: $work/matrix-*.log"
