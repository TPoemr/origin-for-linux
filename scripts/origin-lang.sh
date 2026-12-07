#!/usr/bin/env bash
# origin-lang.sh —— 检查/修复 Origin 的界面语言
#
# 用法:
#   bash ~/.local/bin/origin-lang.sh            # 只报告
#   bash ~/.local/bin/origin-lang.sh --fix      # 关掉英文实例, 重启 wineserver
#
# Origin 的语言设置有三处, 分别在不同的注册表文件:
#   1) userdef.reg : [Control Panel\\International]   (wine 层的 locale)
#        sLanguage=CHS / Locale=00000804 / LocaleName=zh-CN
#   2) user.reg    : [Software\\OriginLab\\Origin 10.2b\\International]
#        LC=dword:...   (Origin 自己的界面语言索引)
#   3) wineserver 进程的环境 (LC_ALL/LC_CTYPE/LANG)
#        —— 它是长驻的, 决定被它拉起的程序用哪种语言。
#        COM/automation 拉起的 Origin 也会继承它。
#
# 常见故障: 终端是 zh_CN.UTF-8, 但 Origin 界面是英文 ——
#           因为那个 wineserver 是在英文 locale 下起来的,
#           而它拉起的 Origin 占住了单实例位置。
set -uo pipefail

# 公共环境探测 (见 _neutron_env.sh)
source "$(dirname "$(readlink -f "$0")")/_neutron_env.sh"
prefix="$PREFIX_DIR"
fix=0
[[ "${1:-}" == "--fix" ]] && fix=1

echo "════════════════════════════════════════════════════════"
echo " Origin 界面语言诊断"
echo "════════════════════════════════════════════════════════"
echo

python3 - "$prefix" <<'PYEOF'
import sys, os, re
prefix = sys.argv[1]
bs = chr(92)*2

def find_section(files, path):
    """path 形如 'Software\\OriginLab\\Origin 10.2b\\International' 或 'Control Panel\\International'"""
    for f in files:
        if not os.path.exists(f):
            continue
        t = open(f, encoding='utf-8', errors='replace').read()
        for prefix_try in ('[Software' + bs, '['):
            sec = prefix_try + path.replace(chr(92), bs) + ']'
            i = t.find(sec)
            if i < 0:
                continue
            j = t.find('\n[', i)
            body = t[i:j if j > 0 else len(t)]
            vals = {}
            for l in body.split('\n'):
                s = l.strip()
                m = re.match(r'^"([^"]+)"=(.*)$', s)
                if m:
                    vals[m.group(1)] = m.group(2)
            if vals:
                return os.path.basename(f), vals
    return None, {}

files = [os.path.join(prefix, x) for x in ('user.reg', 'userdef.reg', 'system.reg')]

print("-- 1. wine 层 locale (注册表) --")
where, vals = find_section(files, 'Control Panel' + chr(92) + 'International')
if vals:
    print("   文件       :", where)
    for k in ('sLanguage', 'LocaleName', 'Locale'):
        if k in vals:
            print("   %-11s:" % k, vals[k])
    ok = 'CHS' in vals.get('sLanguage', '') or 'zh' in vals.get('LocaleName', '').lower()
    print("   状态       :", "✅ 中文" if ok else "❌ 非中文")
else:
    print("   (未找到 Control Panel\\International 段)")

print()
print("-- 2. Origin 自己的界面语言 --")
where, vals = find_section(files, 'Software' + chr(92) + 'OriginLab' + chr(92) + 'Origin 10.2b' + chr(92) + 'International')
if vals:
    print("   文件       :", where)
    print("   LC         :", vals.get('LC', '<无>'))
    p = vals.get('Path', '')
    print("   用户文件    :", p)
    if 'OriginLab' in p:
        tail = p.rsplit('OriginLab', 1)[-1].strip('\\')
        print("   用户文件夹名:", repr(tail), "(中文名 = 之前是中文界面)")
    print("   写入时间   :", end=" ")
    t = open(os.path.join(prefix, 'user.reg'), encoding='utf-8', errors='replace').read()
    m = re.search(r'\[Software' + bs + r'OriginLab' + bs + r'Origin 10\.2b' + bs + r'International\] (\d+)', t)
    if m:
        import datetime
        print(datetime.datetime.fromtimestamp(int(m.group(1))).strftime('%Y-%m-%d %H:%M:%S'))
    else:
        print("?")
else:
    print("   (未找到 OriginLab\\Origin 10.2b\\International 段)")
PYEOF

echo
echo "-- 3. wineserver 的 locale (决定被它拉起的程序用什么语言) --"
ws=$(pgrep -f "wineserver" 2>/dev/null | head -1)
if [[ -n "$ws" ]]; then
    lang=$(tr '\0' '\n' < "/proc/$ws/environ" 2>/dev/null | grep -m1 -E '^(LC_ALL|LC_CTYPE|LANG)=' | cut -d= -f2-)
    echo "   wineserver PID : $ws"
    echo "   locale         : ${lang:-<取不到>}"
    case "$lang" in
        *zh*|*Chinese*) echo "   状态           : ✅ 中文" ;;
        "")            echo "   状态           : ⚠️  取不到(可能是别的用户会话)" ;;
        *)             echo "   状态           : ❌ 非中文 —— 被它拉起的 Origin 会是英文界面" ;;
    esac
else
    echo "   没有 wineserver 在跑 (下次启动会继承当前终端的 locale)"
fi

if [[ $fix -eq 1 ]]; then
    echo
    echo "── 执行修复 ──"
    # ★ 保护: wineserver -k 会杀掉该 prefix 下的**所有**进程。
    #   先确认没有 Origin 在跑, 否则不执行, 只提示。★
    running=$(pgrep -f "Origin64\.exe" 2>/dev/null | head -1)
    if [[ -n "$running" ]]; then
        echo "   ⚠️  Origin 正在运行 (PID $running) —— wineserver -k 会连带杀掉它, 已跳过。"
        echo "       请先关掉 Origin 窗口再运行本脚本。"
        echo
        echo "   或者直接点试用对话框右下角的「简体中文」, Origin 会自己把 LC 写对。"
        exit 0
    fi
    wb="$WIN_BIN/wineserver"
    [[ -x "$wb" ]] || wb="$(command -v wineserver 2>/dev/null || true)"
    WINEPREFIX="$prefix" "$wb" -k 2>/dev/null && echo "   已关闭 wineserver"
    sleep 2
    # 清理陈旧 socket, 否则下一次启动可能连不上 wineserver
    rm -rf /tmp/.wine-$(id -u)/server-* 2>/dev/null && echo "   已清理陈旧 wineserver socket"
    echo
    echo "   现在重新启动:  ~/.local/bin/origin2025b"
else
    echo
    echo "── 建议 ──"
    echo "   界面是英文的话, 先跑:  bash ~/.local/bin/origin-lang.sh --fix"
    echo "   再用 ~/.local/bin/origin2025b 启动。"
    echo "   ★ 最快的办法: 点试用对话框右下角的「简体中文」, Origin 会自己把 LC 写对。"
fi
