#!/usr/bin/env bash
# origin-audit.sh —— Origin 环境的完整静态审计 (不需要跑 wine)
#
# 用法: bash ~/.local/bin/origin-audit.sh
#
# 逐项检查 Origin 能正常工作的所有前提条件, 并给出 ✅/❌ 与修复建议。
set -uo pipefail

# 公共环境探测 (见 _neutron_env.sh)
source "$(dirname "$(readlink -f "$0")")/_neutron_env.sh"
prefix="$PREFIX_DIR"
S32="$prefix/drive_c/windows/system32"
S64="$prefix/drive_c/windows/syswow64"
APP="$prefix/drive_c/Program Files/OriginLab/Origin2025b"
PY="$prefix/drive_c/ProgramData/OriginLab/102b/PyPackage/Py3"
fail=0
warn=0

ok()   { printf "  \033[32m✅\033[0m %s\n" "$1"; }
bad()  { printf "  \033[31m❌\033[0m %s\n" "$1"; fail=$((fail+1)); }
wrn()  { printf "  \033[33m⚠️ \033[0m %s\n" "$1"; warn=$((warn+1)); }
sec()  { printf "\n\033[1m── %s ──\033[0m\n" "$1"; }

echo "════════════════════════════════════════════════════"
echo " Origin 2025b 环境审计"
echo "════════════════════════════════════════════════════"

sec "1. prefix 完整性"
[[ -d "$prefix" ]] && ok "prefix 存在" || { bad "prefix 不存在"; echo "无法继续"; exit 1; }
ts_prefix=$(cat "$prefix/.update-timestamp" 2>/dev/null | tr -d '\r')
runtime="$RUNTIME_DIR"
ts_rt=$(stat -c%Y "$runtime/share/wine/wine.inf" 2>/dev/null)
[[ -n "$ts_prefix" && "$ts_prefix" == "$ts_rt" ]] && ok "戳一致 ($ts_prefix)" || wrn "戳不一致 (prefix=$ts_prefix runtime=$ts_rt) —— prefix 早于 runtime 创建; 不影响启动, 但 DLL 可能有版本差"
[[ -f "$prefix/user.reg" ]] && ok "user.reg 存在" || bad "user.reg 缺失"

sec "2. DLL override (注册表 DllOverrides)"
reg_dump=$(python3 - "$prefix/user.reg" <<'PYEOF'
import sys
t = open(sys.argv[1], encoding='utf-8', errors='replace').read()
i = t.find('[Software\\\\Wine\\\\DllOverrides]')
if i < 0:
    print("NOSECTION"); raise SystemExit
j = t.find('\n[', i+10)
body = t[i:j if j > 0 else len(t)]
for l in body.split('\n'):
    ls = l.strip()
    if ls.startswith('"') and '=' in ls:
        k, v = ls.split('=', 1)
        print(f"{k.strip(chr(34))}\t{v.strip(chr(34))}")
PYEOF
)
if [[ "$reg_dump" == "NOSECTION" ]]; then
    bad "没有 DllOverrides 段"
else
    n=$(printf '%s\n' "$reg_dump" | grep -c .)
    ok "DllOverrides 有 $n 条"
    # 关键的空值条目(会导致 VC++ 走 builtin 而失败)
    empties=$(printf '%s\n' "$reg_dump" | awk -F'\t' '$2=="" {print $1}' | grep -v -E '^(mshtml|msvcr100|msvcr110|msvcr120|msvcr80|msvcr90)$')
    if [[ -z "$empties" ]]; then
        ok "VC++ 系列没有空值条目 (关键! 空值=移除override=走builtin)"
    else
        bad "以下条目是空值(会让 wine 走 builtin 而失败): $(echo $empties)"
        echo "       修复: 把它们改成 \"native,builtin\""
    fi
    for d in vcruntime140 msvcp140 ucrtbase; do
        v=$(printf '%s\n' "$reg_dump" | awk -F'\t' -v k="$d" '$1==k {print $2}')
        if [[ -n "$v" ]]; then
            if [[ "$v" == "native,builtin" ]]; then ok "  $d = $v"
            elif [[ "$v" == "native" ]]; then ok "  $d = $v"
            else bad "  $d = $v  (期望 native 或 native,builtin)"
            fi
        else
            bad "  $d 没有显式条目"
        fi
    done
fi

sec "3. VC++ / UCRT 运行库文件"
for f in vcruntime140.dll vcruntime140_1.dll msvcp140.dll msvcp140_1.dll msvcp140_2.dll \
         msvcp140_atomic_wait.dll msvcp140_codecvt_ids.dll concrt140.dll ucrtbase.dll mfc140u.dll; do
    for scope in system32 syswow64; do
        d="$prefix/drive_c/windows/$scope"
        [[ -d "$d" ]] || continue
        if [[ -f "$d/$f" ]]; then
            t=$(file -b "$d/$f" | grep -o -E "for (MS Windows|WINE)")
            printf "     %-10s %-24s %s\n" "$scope" "$f" "$t"
        fi
    done
done
# 大写变体(wine 加载 native DLL 用精确文件名; import 表里是大写)
miss=0
for f in VCRUNTIME140.dll VCRUNTIME140_1.dll MSVCP140.dll MSVCP140_1.dll MSVCP140_2.dll \
         MSVCP140_ATOMIC_WAIT.dll MSVCP140_CODECVT_IDS.dll CONCRT140.dll; do
    [[ -e "$S32/$f" ]] || { wrn "  缺大写名 $f (system32)"; miss=1; }
done
[[ $miss -eq 0 ]] && ok "大写名变体齐全"

sec "4. UCRT API set 转发器"
c32=$(ls "$S32" 2>/dev/null | grep -c "^api-ms-win-crt")
c64=$(ls "$S32" 2>/dev/null | grep -c "^api-ms-win-core")
c16=$(ls "$S64" 2>/dev/null | grep -c "^api-ms-win-crt")
echo "     system32: api-ms-win-crt=$c32, api-ms-win-core=$c64"
echo "     syswow64: api-ms-win-crt=$c16"
[[ "$c32" -ge 13 ]] && ok "64 位转发器齐全 ($c32 个)" || wrn "64 位转发器不全 ($c32/15) —— 跑 origin-install-ucrt-fwd.sh"
[[ "$c16" -ge 13 ]] && ok "32 位转发器齐全 ($c16 个)" || wrn "32 位转发器不全 ($c16/15)"

sec "5. Origin 程序文件"
for f in Origin64.exe okUtil.dll OStrings.dll Outl.dll ocUtils.dll opencv_core.dll; do
    [[ -f "$APP/$f" ]] && ok "$f" || bad "$f 缺失"
done
n=$(ls "$APP"/*.dll 2>/dev/null | wc -l); echo "     程序目录 DLL 总数: $n"

sec "6. Python 环境"
for p in originpro numpy pandas openpyxl dateutil; do
    d=$(ls -d "$PY/$p" 2>/dev/null | head -1)
    if [[ -n "$d" ]]; then
        v=$(cat "$PY/$p"/*.dist-info/METADATA 2>/dev/null | grep -m1 "^Version:" | cut -d' ' -f2)
        ok "$p ${v:-}"
    else
        bad "$p 缺失"
    fi
done
[[ -f "$PY/PyOrigin.py" ]] && ok "PyOrigin.py (originpro 的底层绑定)" || bad "PyOrigin.py 缺失"

sec "7. .NET (Origin 需要)"
mscoree="$S32/mscoree.dll"
[[ -f "$mscoree" ]] && ok "mscoree.dll 存在 ($(stat -c%s "$mscoree") bytes, $(file -b "$mscoree" | grep -o -E 'for (MS Windows|WINE)'))" || bad "mscoree.dll 缺失 —— .NET 没装好"
# .NET 运行时本体在 Microsoft.NET\Framework(64)\v4.0.30319\, 不在 system32
fw64="$prefix/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319"
fw32="$prefix/drive_c/windows/Microsoft.NET/Framework/v4.0.30319"
for f in clr.dll mscorlib.dll; do
    [[ -f "$fw64/$f" ]] && ok "  .NET 4.0.30319 (64位) $f" || bad "  缺 $f (Framework64)"
    [[ -f "$fw32/$f" ]] && ok "  .NET 4.0.30319 (32位) $f" || wrn "  缺 $f (Framework, 32位)"
done

sec "8. 许可"
lic="$prefix/drive_c/ProgramData/OriginLab/102b/License"
if [[ -d "$lic" ]]; then
    ok "许可目录存在"
    ls "$lic" 2>/dev/null | head -3 | sed 's/^/     /'
else
    wrn "没找到许可目录 (OriginLab/102b/License) —— 可能还没激活"
fi

sec "9. 系统资源"
avail=$(awk '/^MemAvailable/{printf "%.1f", $2/1024/1024}' /proc/meminfo)
tot=$(awk '/^MemTotal/{printf "%.1f", $2/1024/1024}' /proc/meminfo)
sw=$(awk '/^SwapTotal/{t=$2} /^SwapFree/{f=$2} END{printf "%.1f", (t-f)/1024/1024}' /proc/meminfo)
echo "     物理内存 ${tot} GiB, 可用 ${avail} GiB, zram 已用 ${sw} GiB"
awk -v a="$avail" 'BEGIN{exit !(a<5.0)}' && wrn "可用内存 < 5 GiB, 跑 Origin 可能吃紧" || ok "可用内存充足"
df -h "$prefix" 2>/dev/null | tail -1 | awk '{printf "     prefix 磁盘: %s 已用 %s 可用\n",$3,$4}'

sec "10. 遗留进程 / 陈旧 socket"
stale=$(ls /tmp/.wine-1000/ 2>/dev/null | grep -c "^server-")
[[ "$stale" -gt 0 ]] && wrn "有 $stale 个陈旧 wineserver socket (/tmp/.wine-1000/)" || ok "无陈旧 wineserver socket"
pgrep -f "Origin64|wineserver" >/dev/null 2>&1 && wrn "还有 wine 进程在跑" || ok "无遗留 wine 进程"

echo
echo "════════════════════════════════════════════════════"
printf " 结果: ❌ %d 项失败, ⚠️ %d 项警告\n" "$fail" "$warn"
echo "════════════════════════════════════════════════════"
[[ $fail -eq 0 ]] && echo " ✅ 关键项全部通过" || echo " ❌ 有失败项, 见上面 ❌"
echo
echo " 修复脚本: ~/.local/bin/origin-install-ucrt-fwd.sh   (装转发器 + 修 override)"
echo "           ~/.local/bin/fix-vcxx-case.sh --apply     (补大写名变体)"
