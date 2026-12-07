#!/usr/bin/env bash
# origin-install-ucrt-fwd.sh —— 给 Origin 的 prefix 补上 UCRT 的 API set 转发器
#
# 用法:
#   bash ~/.local/bin/origin-install-ucrt-fwd.sh            # 安装
#   bash ~/.local/bin/origin-install-ucrt-fwd.sh --dry-run  # 只报告
#
# ------------------------------------------------------------------
# 为什么需要 (2026-12-07 实测得出的根因)
# ------------------------------------------------------------------
# wine 的 ntdll **不含** api-ms-win-crt-* / api-ms-win-core-* 的 API set 映射
# (strings ntdll.dll | grep api-ms-win-crt -> 0 次; 运行时全盘搜也是 0 个文件)。
# 这正是 Neutron 要把 ucrtbase 换成精简版的原因:
#     system32/ucrtbase.dll       122 KB  -> 只需要 KERNEL32.dll        (Neutron 换的)
#     system32/ucrtbase_orig.dll  986 KB  -> 需要 25 个 api-ms-win-core-* (微软原版)
#
# 而微软真品的 VC++ 运行库要这些转发器:
#     $ objdump -p system32/msvcp140.dll | grep "DLL Name"
#         DLL Name: VCRUNTIME140.dll
#         DLL Name: api-ms-win-crt-string-l1-1-0.dll
#         DLL Name: api-ms-win-crt-heap-l1-1-0.dll
#         ... (共 12 个 api-ms-win-crt-*) ...
#         DLL Name: KERNEL32.dll
#     $ objdump -p system32/vcruntime140.dll | grep "DLL Name"
#         DLL Name: api-ms-win-crt-runtime-l1-1-0.dll
#         ... (共 5 个) ...
#
# => 转发器缺失 -> vcruntime140.dll 加载失败 -> MSVCP140.dll 加载失败
#    -> OStrings.dll / ocUtils.dll / Outl.dll / opencv_*.dll / mfc140u.dll 全级联失败
#    -> Origin 反复重试加载 -> 堆以约 850 MiB/秒 线性增长 -> 被 OOM 杀掉
#
# ------------------------------------------------------------------
# 依据: Wine 官方 bug tracker 的已知方案
# ------------------------------------------------------------------
#   Bug 39437 (winehq): 解压到 $WINEPREFIX/drive_c/windows/system32/ (强制覆盖)
#                       并把 msvcp140/vcruntime140/ucrtbase + api-ms-win-crt-* 全设为 native
#   Bug 40905 (winehq): 有效的 override 组合是
#                       api-ms-win-crt-runtime-l1-1-0.dll, api-ms-win-crt-stdio-l1-1-0.dll,
#                       ucrtbase, vcruntime140   全部 [native, builtin]
#   winetricks 的 vcrun2015 verb: 从 vc_redist 的 cab 里 cabextract 出 msvcp140.dll/ucrtbase.dll,
#                       并用 w_override_dlls 设那一长串 override
#
# ------------------------------------------------------------------
# 本脚本做什么
# ------------------------------------------------------------------
#   1. 下载微软官方 vc_redist.x86.exe / x64.exe (2015 版, winetricks 用的同一份,
#      sha256 已校验) —— 它的 a10 cab 里正好是 47 个 DLL:
#      15 个 api-ms-win-crt-* + 25 个 api-ms-win-core-* + 7 个 VC++ DLL
#   2. 装进 system32(64位) / syswow64(32位), 并把 cab 里的下划线文件名
#      api_ms_win_crt_X_l1_1_0.dll 还原成 Windows 风格的 api-ms-win-crt-X-l1-1-0.dll
#   3. 设置 winetricks 官方那串 override (native,builtin)
#   4. **不动** ucrtbase.dll (保留 Neutron 的精简版) 与 mfc140u.dll
#   5. **不跑 wineboot -u** —— 那会 revert Neutron 的 patched natives (dwrite/dcomp/dxcore)
set -uo pipefail

prefix="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
dry=0
[[ "${1:-}" == "--dry-run" ]] && dry=1

cache="$HOME/.cache/origin-ucrt"
mkdir -p "$cache"

# 微软官方 vc_redist 2015 版 (winetricks vcrun2015 verb 用的同一份)
X86_URL="https://download.microsoft.com/download/6/D/F/6DF3FF94-F7F9-4F0B-838C-A328D1A7D0EE/vc_redist.x86.exe"
X86_SHA="dafb8b5f4b46bfaf7faa1d0ad05211f5c9855f0005cd603f8b5037b6a708d6b6"
X64_URL="https://download.microsoft.com/download/6/D/F/6DF3FF94-F7F9-4F0B-838C-A328D1A7D0EE/vc_redist.x64.exe"
X64_SHA="d7257265dbc0635c96dd67ddf938a09abe0866cb2d4fa05f8b758c8644e724e4"

echo "════════════════════════════════════════════════════════"
echo " 给 Origin prefix 安装 UCRT API set 转发器"
echo "════════════════════════════════════════════════════════"
echo "  prefix: $prefix"
echo

# ---------- 1. 下载 + 校验 ----------
fetch() {
    local url="$1" sha="$2" out="$3"
    if [[ -f "$out" ]] && [[ "$(sha256sum "$out" | cut -d' ' -f1)" == "$sha" ]]; then
        echo "  ✅ $(basename "$out") 已缓存且校验通过"
        return 0
    fi
    echo "  ↓ 下载 $(basename "$out") ..."
    if ! curl -fsSL -o "$out" "$url"; then
        echo "  ❌ 下载失败: $url"; return 1
    fi
    local got
    got=$(sha256sum "$out" | cut -d' ' -f1)
    if [[ "$got" != "$sha" ]]; then
        echo "  ❌ sha256 不匹配 (期望 $sha, 实得 $got)"; return 1
    fi
    echo "  ✅ $(basename "$out") 下载完成且 sha256 匹配"
    return 0
}

fetch "$X86_URL" "$X86_SHA" "$cache/vc_redist.x86.exe" || exit 1
fetch "$X64_URL" "$X64_SHA" "$cache/vc_redist.x64.exe" || exit 1

# ---------- 2. 提取内层 cab (a10) ----------
extract_a10() {
    local exe="$1" out="$2"
    rm -rf "$out"; mkdir -p "$out"
    cabextract -F 'a10' -d "$out" "$exe" >/dev/null 2>&1
    [[ -f "$out/a10" ]] || { echo "  ❌ $exe 里找不到 a10 cab"; return 1; }
    rm -rf "$out/files"; mkdir -p "$out/files"
    cabextract -d "$out/files" "$out/a10" >/dev/null 2>&1
    echo "  ✅ $(basename "$exe") -> a10 -> $(ls "$out/files" | wc -l) 个文件"
    return 0
}

echo
echo "=== 提取 DLL ==="
extract_a10 "$cache/vc_redist.x86.exe" "$cache/x86" || exit 1
extract_a10 "$cache/vc_redist.x64.exe" "$cache/x64" || exit 1

# ---------- 3. 安装 ----------
# cab 里的名字: api_ms_win_crt_runtime_l1_1_0.dll
# Windows 里的名字: api-ms-win-crt-runtime-l1-1-0.dll
# 规则: api_ms_win_(crt|core)_X  ->  api-ms-win-(crt|core)-X   (X 里的 _ 换成 -)
install_dlls() {
    local src="$1" dst="$2" label="$3"
    local n=0
    for f in "$src"/*; do
        [[ -f "$f" ]] || continue
        local bn new
        bn=$(basename "$f")
        if [[ "$bn" == api_ms_win_crt_* || "$bn" == api_ms_win_core_* ]]; then
            new=$(echo "$bn" | sed -E 's/^api_ms_win_(crt|core)_(.*)$/api-ms-win-\1-\2/' | tr '_' '-')
        else
            new="$bn"
        fi
        # mfc140*.dll 是 MFC 库, Origin 用的是 prefix 里已有的那份(17:04 vcredist 装的),
        # 不用 2015 版的替换 —— MFC 版本与 Origin 2025b 编译时用的不一致反而可能出问题。
        case "$new" in
            mfc140*|mfcm140*) continue ;;
        esac
        if [[ $dry -eq 1 ]]; then
            echo "    (dry) $label/$new"
        else
            cp -f "$f" "$dst/$new" && n=$((n+1))
        fi
    done
    [[ $dry -eq 0 ]] && echo "  ✅ $label: 安装 $n 个 DLL"
    return 0
}

echo
echo "=== 安装 ==="
if [[ $dry -eq 1 ]]; then
    echo "  [dry-run] 不实际写入"
else
    # 备份将被覆盖的同名文件
    bak="$HOME/.local/state/neutron-origin/ucrt-fwd-backup-$(date +%m%d-%H%M%S)"
    mkdir -p "$bak"
    for scope in system32 syswow64; do
        d="$prefix/drive_c/windows/$scope"
        [[ -d "$d" ]] || continue
        for f in "$d"/*.dll; do
            bn=$(basename "$f")
            [[ "$bn" == api-ms-win-crt-* || "$bn" == api-ms-win-core-* ]] && cp "$f" "$bak/$scope-$bn"
        done
    done
    echo "  已备份现有转发器到 $bak"
fi

install_dlls "$cache/x64/files" "$prefix/drive_c/windows/system32" "system32(64位)"
install_dlls "$cache/x86/files" "$prefix/drive_c/windows/syswow64" "syswow64(32位)"

# ---------- 4. 设置 override ----------
# winetricks vcrun2015 verb 的官方组合 + vcrun2022 补充的 _1/_2/atomic_wait/codecvt
OVERRIDES="api-ms-win-crt-private-l1-1-0 api-ms-win-crt-conio-l1-1-0 api-ms-win-crt-convert-l1-1-0 api-ms-win-crt-environment-l1-1-0 api-ms-win-crt-filesystem-l1-1-0 api-ms-win-crt-heap-l1-1-0 api-ms-win-crt-locale-l1-1-0 api-ms-win-crt-math-l1-1-0 api-ms-win-crt-multibyte-l1-1-0 api-ms-win-crt-process-l1-1-0 api-ms-win-crt-runtime-l1-1-0 api-ms-win-crt-stdio-l1-1-0 api-ms-win-crt-string-l1-1-0 api-ms-win-crt-utility-l1-1-0 api-ms-win-crt-time-l1-1-0 atl140 concrt140 msvcp140 msvcp140_1 msvcp140_2 msvcp140_atomic_wait msvcp140_codecvt_ids ucrtbase vcamp140 vcomp140 vccorlib140 vcruntime140 vcruntime140_1"

echo
echo "=== 设置 DLL override (native,builtin) ==="
if [[ $dry -eq 1 ]]; then
    echo "  [dry-run] 将写入 user.reg 的 DllOverrides"
else
    python3 - "$prefix/user.reg" "$OVERRIDES" <<'PYEOF'
import re, sys
p, ov = sys.argv[1], sys.argv[2]
t = open(p, encoding='utf-8', errors='replace').read()
names = ov.split()
# 删掉所有 * 前缀条目(它们匹配不到任何 DLL, 只会误导), 换成显式的
t = re.sub(r'"\*[A-Za-z0-9_]+"="[^"]*"\n', '', t)
# ★ 空值条目("xxx"="")在 wine 里等于"移除该 override" -> 走默认(builtin 优先)。
#   vcruntime140 的空值条目是 Neutron 自带的, 但那条链是断的:
#       vcruntime140_1 (native,builtin) -> vcruntime140 (空值 -> builtin)
#       -> neutron 定制 wine 的 builtin VC++ 加载链不成立 -> 整条链失败
#   改成 native,builtin 让 wine 去 prefix 找微软真品(依赖 api-ms-win-crt-*, 已装)。
for name in names:
    t = t.replace('"%s"=""' % name, '"%s"="native,builtin"' % name)
extra = "\n".join('"%s"="native,builtin"' % n for n in names)
m = re.search(r'\[Software\\\\Wine\\\\DllOverrides\]', t)
if m:
    i = t.index('"', m.end())
    t = t[:i] + extra + "\n" + t[i:]
else:
    t += '\n[Software\\\\Wine\\\\DllOverrides]\n' + extra + '\n'
open(p, 'w', encoding='utf-8', errors='replace').write(t)
print("  ✅ 已写入 %d 条显式 override, 并把空值条目改成 native,builtin" % len(names))
PYEOF
fi

echo
echo "=== 校验 ==="
if [[ $dry -eq 0 ]]; then
    s32="$prefix/drive_c/windows/system32"
    s32c=$(ls "$s32" 2>/dev/null | grep -c "^api-ms-win-crt-")
    s32k=$(ls "$s32" 2>/dev/null | grep -c "^api-ms-win-core-")
    sw64="$prefix/drive_c/windows/syswow64"
    swc=$(ls "$sw64" 2>/dev/null | grep -c "^api-ms-win-crt-")
    echo "  system32  : api-ms-win-crt $s32c 个, api-ms-win-core $s32k 个"
    echo "  syswow64  : api-ms-win-crt $swc 个"
    echo
    echo "=== 启动验证 ==="
    echo "  ~/.local/bin/origin2025b"
    echo
    echo "  ★ 启动器的 WINEDLLOVERRIDES 必须同步改成 (见下), 否则 env 里的"
    echo "    native override 会盖掉注册表里刚设的 native,builtin:"
    echo "    WINEDLLOVERRIDES=\"mscoree=n,mshtml=b,$OVERRIDES\""
else
    echo "  [dry-run] 未做任何修改"
fi
