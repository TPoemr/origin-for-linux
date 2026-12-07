#!/usr/bin/env bash
# origin-selftest.sh —— 自动跑 Origin 功能自测
#
# 用法:
#   bash ~/.local/bin/origin-selftest.sh
#
# 流程:
#   1. 静态审计 (不需要 wine)
#   2. 把自测脚本存成 .cpp (Origin 的 Python 脚本扩展名)
#   3. 用官方的 RunOriginFile.exe 触发执行:
#        RunOriginFile.exe <file.cpp>  ->  Origin 里执行 ed.open(<file>)
#      (该 exe 是 OriginLab 官方 VB6 工具, 走 Origin.Application COM 接口;
#       它自己的字符串里写着: .cpp -> ed.open(%B), .opj -> doc -o %B)
#   4. 等报告出现, 读出来
#
# ★ Startup 目录那条路不行: 实测 Origin 不会自动执行 Startup 里的 .py/.ogs,
#   所以改走 RunOriginFile.exe 这条官方通道。
set -uo pipefail

# 公共环境探测 (见 _neutron_env.sh)
source "$(dirname "$(readlink -f "$0")")/_neutron_env.sh"
prefix="$PREFIX_DIR"
winebin="$WIN_BIN"
lib32="$LIB32"
appdir="$prefix/drive_c/Program Files/OriginLab/Origin2025b"
pypkg="$prefix/drive_c/ProgramData/OriginLab/102b/PyPackage/Py3"
selftest="$HOME/.local/bin/origin-selftest.py"
report="$HOME/.local/state/neutron-origin/selftest-report.txt"
work="$HOME/.local/state/neutron-origin"
mkdir -p "$work"

cleanup() { pkill -f "Origin64\.exe" 2>/dev/null; }
trap cleanup EXIT

echo "════════════════════════════════════════════════════════"
echo " 1) 静态审计"
echo "════════════════════════════════════════════════════════"
bash "$HOME/.local/bin/origin-audit.sh" 2>&1 | tail -26
echo

echo "════════════════════════════════════════════════════════"
echo " 2) 准备自测脚本 (.cpp = Origin 的 Python 脚本扩展名)"
echo "════════════════════════════════════════════════════════"
rm -f "$report"

cpp="$appdir/origin_selftest.cpp"
cp "$selftest" "$cpp" && echo " ✅ $cpp"
cp "$selftest" "$pypkg/origin_selftest.py" 2>/dev/null && echo " ✅ $pypkg/origin_selftest.py"
echo

echo "════════════════════════════════════════════════════════"
echo " 3) 通过 Origin 的 COM 接口触发 (最多 180 秒)"
echo "════════════════════════════════════════════════════════"

export WINEPREFIX="$prefix" WINEARCH=win64 WINEDEBUG=-all
export WINESERVER="$winebin/wineserver" PATH="$winebin:$PATH"
export LD_LIBRARY_PATH="$lib32${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree=n,mshtml=b}"
if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
    unset DISPLAY; export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
else
    export DISPLAY="${DISPLAY:-:0}"
fi

cd "$appdir" || exit 1
runner=("$winebin/wine")
[[ -x "$HOME/.local/bin/wine-nobus" ]] && runner=("$HOME/.local/bin/wine-nobus" "$winebin/wine")

# 路径短的 VBS 放在 appdir 下, 避免长路径与转义
cp "$HOME/.local/bin/origin-selftest.vbs" "$appdir/origin_selftest.vbs"

# ★ 先正常启动一个 Origin 实例 ★
#   Origin.ApplicationSI = "连到已在运行的实例" (Single Instance)
#   Origin.Application   = "新起一个 automation 实例"
# 后者新建的实例可能不处理我们发的 LabTalk 命令 ——
# 所以先起一个正常的 GUI 实例, 再让 VBS 用 SI 连它。
echo "  启动 Origin (给 SI 连接用) ..."
("${runner[@]}" Origin64.exe > "$work/origin-gui.log" 2>&1 &)
for i in $(seq 1 40); do
    pgrep -f "Origin64\.exe" >/dev/null 2>&1 && break
    sleep 1
done
sleep 15
echo "  Origin PID: $(pgrep -f 'Origin64\.exe' | head -1)"

# 再用 COM 触发
("${runner[@]}" cscript.exe "C:\\Program Files\\OriginLab\\Origin2025b\\origin_selftest.vbs" \
    > "$work/selftest-vbs.log" 2>&1 &)

marker="$work/selftest-marker.txt"
probe="$work/com-probe.txt"
rm -f "$report" "$marker" "$probe"

last_lines=0
for i in $(seq 1 180); do
    if [[ -f "$report" ]]; then
        sleep 1
        echo
        echo "════════════════════════════════════════════════════════"
        echo " 4) 自测报告"
        echo "════════════════════════════════════════════════════════"
        cat "$report"
        echo
        echo "────────────────────────────────────────────────────────"
        echo " VBScript (COM 客户端) 的输出:"
        echo "────────────────────────────────────────────────────────"
        cat "$work/selftest-vbs.log" 2>/dev/null | sed 's/^/   /'
        exit 0
    fi
    sleep 1
    if [[ $((i % 20)) -eq 0 ]]; then
        echo "  ... 等待中 (${i}s)"
        # 只显示新出现的行, 不重复刷屏
        tail -n +$((last_lines + 1)) "$work/selftest-vbs.log" 2>/dev/null | sed 's/^/     /'
        last_lines=$(wc -l < "$work/selftest-vbs.log" 2>/dev/null || echo 0)
        [[ -f "$marker" ]] && echo "     ★ 脚本已被调用 (marker 存在)"
        [[ -f "$probe" ]] && echo "     ★ COM 探针成功 (Origin 能写文件)"
    fi
done

echo
echo "⚠️  180 秒内没等到报告。诊断:"
echo
[[ -f "$probe" ]] && echo "   ✅ COM 探针成功 —— COM 到达了 Origin, 且 Origin 能写文件" \
                  || echo "   ❌ COM 探针失败 —— COM 没到达 Origin, 或 LabTalk 命令/重定向不被支持"
[[ -f "$marker" ]] && echo "   ✅ 脚本被调用了 —— 说明命令名对, 但脚本内部有问题" \
                    || echo "   ❌ 脚本没被调用 —— LabTalk 命令名不对 (run -p / python / ed.open 都不认)"
echo
echo "   VBScript 的输出:"
cat "$work/selftest-vbs.log" 2>/dev/null | sed 's/^/     /'
echo
echo "   手动跑法 (Origin 窗口 → 脚本窗口 → 新建 → 粘贴 → 运行):"
echo "     exec(open(r'C:\\\\Program Files\\\\OriginLab\\\\Origin2025b\\\\origin_selftest.cpp', encoding='utf-8').read())"
echo
echo "   或 Origin 命令窗口 (Ctrl+Shift+O):"
echo "     python \"C:\\\\Program Files\\\\OriginLab\\\\Origin2025b\\\\origin_selftest.cpp\""
