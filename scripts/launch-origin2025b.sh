#!/usr/bin/env bash
# origin2025b —— Origin 2025b 启动器 (Neutron / neutron-wine 11.10-240)
#
# 用法:
#   origin2025b                    # 正常启动
#   origin2025b --check            # 只打印环境自检
#   origin2025b --project <file>   # 打开工程文件 (.opju / .opj)
#
# 说明:
#   * Origin 的嵌入式 Python 运行时在 64Bit/PyDLLs (python311.dll + OPython.dll
#     + _PyOrigin.pyd), pip 由 python311.zip 在首次运行时展开。
#   * OpenGL 走 Origin 自带的 ANGLE (OpenGL ES -> Vulkan/D3D), 不经过 DXVK,
#     所以 Neutron 的 NEUTRON_GL_LEGACY_NO_FLOAT gate 对 3D 曲面图无影响。
set -euo pipefail

# 公共环境探测 (见 _neutron_env.sh)
source "$(dirname "$(readlink -f "$0")")/_neutron_env.sh"
prefix="$PREFIX_DIR"
runtime_ver="${RUNTIME_VER:-11.10-240}"

# neutron 运行时位置: 优先标准布局, 再找 neutron-deploy 布局
neutron_root="${NEUTRON_ROOT:-$HOME/.local/share/neutron}"
winebin="$WIN_BIN"
if [[ ! -x "$winebin/wine" ]]; then
    winebin=""
    for cand in \
        "$neutron_root/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/bin" \
        "$neutron_root/runtime/neutron-wine-$runtime_ver/bin" \
        "$neutron_root/../neutron-deploy/xdg/data/neutron/runtimes/neutron-wine-$runtime_ver/bin"
    do
        [[ -x "$cand/wine" ]] && winebin="$cand" && break
    done
fi
if [[ -z "$winebin" ]]; then
    for root in "$neutron_root" /run/media/*/winer/neutron-deploy /media/*/winer/neutron-deploy; do
        [[ -d "$root" ]] || continue
        w=$(find "$root" -maxdepth 7 -type f -path "*neutron-wine*/bin/wine" 2>/dev/null | head -1 || true)
        [[ -n "$w" ]] && winebin="$(dirname "$w")" && break
    done
fi

# 32 位库 (lib32root) —— 缺了 wine 会报 "cannot find the FreeType font library"
lib32="$LIB32"
if [[ -z "$lib32" ]]; then
    lib32=""
    for cand in "$neutron_root/lib32root/usr/lib32" \
                "$neutron_root/../neutron-deploy/lib32root/usr/lib32" \
                /run/media/*/winer/neutron-deploy/lib32root/usr/lib32; do
        [[ -f "$cand/libfreetype.so" ]] && lib32="$cand" && break
    done
fi

exe_dir="$EXE_DIR"
exe="$exe_dir/Origin64.exe"

if [[ "${1:-}" == "--check" ]]; then
    echo "prefix : $prefix"
    echo "exe    : $exe"
    echo "wine   : ${winebin:-<未找到>}/wine"
    echo "lib32  : ${lib32:-<未找到>}"
    echo
    [[ -f "$exe" ]] && echo "  ✅ Origin64.exe 存在" || echo "  ❌ Origin64.exe 缺失"
    [[ -n "$winebin" ]] && echo "  ✅ wine 运行时可用" || echo "  ❌ wine 运行时不可用 (外部盘未挂载?)"
    [[ -n "$lib32" ]] && echo "  ✅ 32 位库可用" || echo "  ❌ 缺 32 位 libfreetype"
    py=$(find "$exe_dir/64Bit/PyDLLs" -iname "python311.dll" 2>/dev/null | head -1 || true)
    [[ -n "$py" ]] && echo "  ✅ 嵌入式 Python 就位 ($(basename "$py"))" || echo "  ⚠️  未找到嵌入式 Python"
    exit 0
fi

if [[ ! -f "$exe" ]]; then
    echo "找不到 $exe" >&2
    echo "请先跑 ~/.local/bin/install-origin2025b.sh" >&2
    exit 1
fi
if [[ -z "$winebin" ]]; then
    echo "找不到 Neutron 的 wine 运行时。" >&2
    echo "如果它装在外部盘上, 请先挂载该盘。" >&2
    exit 1
fi

export WINEPREFIX="$prefix" WINEARCH=win64 WINEDEBUG=-all
export WINESERVER="$winebin/wineserver" PATH="$winebin:$PATH"
# ------------------------------------------------------------------
# DLL 覆盖 (2026-12-07 实测定案)
# ------------------------------------------------------------------
# ★ 根因 ★
#   wine 的 ntdll **不含** api-ms-win-crt-* / api-ms-win-core-* 的 API set 映射
#   (strings ntdll.dll | grep api-ms-win-crt -> 0 次; 运行时全盘搜也是 0 个文件)。
#   这正是 Neutron 把 ucrtbase 换成精简版的原因:
#       system32/ucrtbase.dll       122 KB -> 只需 KERNEL32.dll         (Neutron 换的)
#       system32/ucrtbase_orig.dll  986 KB -> 需 25 个 api-ms-win-core-* (微软原版)
#
#   而微软真品的 VC++ 运行库要这些转发器:
#       msvcp140.dll     -> VCRUNTIME140.dll + 12 个 api-ms-win-crt-*
#       vcruntime140.dll -> 5 个 api-ms-win-crt-*
#   => 转发器缺失 -> vcruntime140.dll 失败 -> MSVCP140.dll 失败
#      -> OStrings/ocUtils/Outl/opencv_*/mfc140u 全级联失败
#      -> Origin 反复重试加载 -> 堆约 850 MiB/秒 -> 被 OOM 杀
#
# ★ 修复 ★
#   ~/.local/bin/origin-install-ucrt-fwd.sh 把转发器装进 prefix,
#   并在 user.reg 里设成 native,builtin。
#
# ★ 这里为什么不在 env 里设 VC++ 的 override ★
#   1) WINEDLLOVERRIDES 环境变量的模式是**单字符**(n / b / nb),
#      "native,builtin" 这种写法只在**注册表**的 DllOverrides 里有效。
#   2) 矩阵4 实测: env 里带 vcruntime140=n / msvcp140=n 会让 Origin **更早死**
#      (模块 34、存活否), 而只写 mscoree=n 时能加载 41 个模块并存活 25 秒。
#   => VC++ 的 override 全部交给 user.reg 的 DllOverrides(由
#      origin-install-ucrt-fwd.sh 写入), env 这里只留必要的两项。
#      mscoree 必须 n: .NET 4.8 是 neutron 装进 prefix 的微软真品, 不能用 wine 的 stub。
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree=n,mshtml=b}"

# ------------------------------------------------------------------
# wineserver 的 locale (2026-12-07)
# ------------------------------------------------------------------
# wine 的界面/程序 locale 由 wineserver 的环境决定 —— wineserver 是长驻的,
# 它继承的是**它自己被启动时**的环境。如果那个 wineserver 是在英文 locale
# 下起来的, 经由它启动的 Origin (含 COM/automation) 就会是英文界面。
#
# ★ 这里只**检测并提示**, 绝不自动 `wineserver -k` ★
#   wineserver -k 会杀掉该 prefix 下的**所有**进程(包括刚启动的 Origin),
#   并可能留下陈旧 socket 导致之后启动失败 —— 2026-12-07 就因此打不开过。
#   需要重启 wineserver 时, 请手动跑 ~/.local/bin/origin-lang.sh --fix
#   (在没开 Origin 的时候)。
# ★ 注意 || true ★
#   脚本顶部有 `set -euo pipefail`; pgrep 无匹配时返回 1, 配合 pipefail
#   会让**整个脚本静默退出** —— 表现为"应用打不开且没有任何日志"。
#   2026-12-07 就因此踩过一次: wineserver 刚被 --fix 杀掉 -> pgrep 无匹配 -> 脚本自杀。
ws_pid=$(pgrep -x wineserver 2>/dev/null | head -1 || true)
if [[ -n "$ws_pid" && -r "/proc/$ws_pid/environ" ]]; then
    ws_lang=$(tr '\0' '\n' < "/proc/$ws_pid/environ" 2>/dev/null \
              | grep -m1 -E '^(LC_ALL|LC_CTYPE|LANG)=' | cut -d= -f2- || true)
    if [[ -n "$ws_lang" && "$ws_lang" != *zh* && "$ws_lang" != *Chinese* ]]; then
        echo "  ⚠️  wineserver 的 locale 是 '$ws_lang' (非中文) —— Origin 界面会是英文。" >&2
        echo "      需要中文界面: 关掉 Origin 后跑 ~/.local/bin/origin-lang.sh --fix" >&2
    fi
fi
# 只在变量未设置时才给默认值, 避免覆盖用户已有的 locale 设置
export LC_ALL="${LC_ALL:-${LANG:-}}"
export LANG="${LANG:-}"

# ------------------------------------------------------------------
# 清理陈旧 wineserver socket (2026-12-07)
# ------------------------------------------------------------------
# wineserver 被 `wineserver -k` 杀掉后, /tmp/.wine-<uid>/server-*/ 目录会残留。
# 下次启动时 wine 会去连这个死掉的 socket, 表现为**应用打不开**。
# 只删"没有 socket 文件"的目录 —— 有 socket 说明 wineserver 还活着, 不能动。
if [[ -d "/tmp/.wine-$(id -u)" ]]; then
    for d in "/tmp/.wine-$(id -u)"/server-*; do
        [[ -d "$d" ]] || continue
        if [[ ! -S "$d/socket" ]]; then
            # ★ 用 if 而不是 `rm && echo` —— 后者在 rm 失败时返回非零,
            #   配合 set -e 会让脚本静默退出。★
            if rm -rf "$d" 2>/dev/null; then
                echo "  已清理陈旧 wineserver socket: $(basename "$d")" >&2
            fi
        fi
    done
fi


# ------------------------------------------------------------------
# 显示驱动: 必须跟 Neutron 的 apply_session_display() 一致 (2026-12-07)
# ------------------------------------------------------------------
# Neutron 的 patched wine 有原生 Wayland 驱动 (winewayland), 源码注释:
#   "every graphics fix so far lives in winewayland"
#   "X11 support is experimental"
#   apply_session_display() 在 wayland 模式下 **pop 掉 DISPLAY**,
#   只留 WAYLAND_DISPLAY; 并把 prefix 的 HKCU\Software\Wine\Drivers
#   的 Graphics 值写成 "wayland"。
#
# 本机是 Wayland 会话 (XDG_SESSION_TYPE=wayland), prefix 里也确实已经是
# "Graphics"="wayland", 但环境里留着 DISPLAY=:0 —— 与 PS/PR 的启动环境
# 不一致(它们走 neutron launch, 那个路径会 pop 掉 DISPLAY)。
# 这里按 Neutron 的规则对齐。
if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
    unset DISPLAY
    export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
    graph_mode="wayland"
else
    export DISPLAY="${DISPLAY:-:0}"
    graph_mode="x11"
fi

if [[ -n "$lib32" ]]; then
    export LD_LIBRARY_PATH="$lib32${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

# ------------------------------------------------------------------
# EGL / GL 配置 (2026-12-07 实测修正, 第二版)
# ------------------------------------------------------------------
# Origin 的 ANGLE (OpenGL ES -> Vulkan) 依赖 EGL。
#
# ★★ 两次踩坑的完整因果链 ★★
#
# 【第一版】设了 MESA_LOADER_DRIVER_OVERRIDE=radeon
#   mesa 26 早就没有 radeon (GL 1.4 老驱动) -> 必然失败。
#
# 【第二版】改设 MESA_LOADER_DRIVER_OVERRIDE=iris —— 仍然失败, 但错误变了:
#       MESA: warning: Driver does not support the 0x1638 PCI ID.
#       MESA-EGL: warning: egl: failed to create dri2 screen
#   0x1638 = AMD Cezanne (本机的集显, 1002:1638, amdgpu 驱动)。
#   **iris 是现代 gallium 驱动, 不支持 Vega/GCN 架构**; Vega 归 radeonsi 管。
#   (mesa 26 的 radeonsi_drv_video.so 里能查到 vega10/vega12/carrizo/raven,
#    证明 radeonsi 支持 Vega, iris 不支持)
#   => 强制 iris 等于强制一个不认识这块卡的驱动, dri2 screen 必然创建失败。
#
# 【正确做法】什么都不设, 让 mesa 自己按设备选驱动:
#   mesa 会为 AMD 卡选 radeonsi (支持 Vega), 一切正常。
#   本机的 Photoshop / Premiere 就是这个配置:
#       egl : __EGL_VENDOR_LIBRARY_FILENAMES=(unset: system default)
#
# 关于 NVIDIA: 本机是**按需加载** (/etc/modprobe.d/90-nvidia-on-demand.conf
# 里 blacklist nvidia/nvidia_drm/nvidia_modeset), 默认不加载, 要用
# /usr/local/bin/nvidia-on 才加载。所以 EGL 枚举时 NVIDIA 设备探测失败是
# **正常现象** —— PS/PR 同样会遇到, 靠 mesa 回落即可, 不需要特别处理。
#   (NVIDIA 用户态库 620.85.02 装着, 但内核模块没加载)
unset MESA_LOADER_DRIVER_OVERRIDE
unset LIBGL_DRIVERS_PATH
export __GLX_VENDOR_LIBRARY_NAME="${__GLX_VENDOR_LIBRARY_NAME:-mesa}"
# 明确不要软件渲染 —— llvmpipe 跑 Origin 的 3D 会慢到不可用
export LIBGL_ALWAYS_SOFTWARE="${LIBGL_ALWAYS_SOFTWARE:-0}"

# 内存保护: 这台机器 13 GiB, Origin 在 EGL 异常时能吃到 6.6 GB。
# 加上 systemd 内存上限, 让它自己 OOM 退出, 而不是把桌面拖垮。
# ORIGIN_MEM_MAX=8G 可调; ORIGIN_NO_MEM_LIMIT=1 关闭。
mem_max="${ORIGIN_MEM_MAX:-5G}"

# 日志落盘: 从桌面图标启动时 stderr 没人看得到, 落到文件里下次好查。
log_dir="$HOME/.local/state/neutron-origin"
mkdir -p "$log_dir" 2>/dev/null
log_file="$log_dir/origin-$(date +%Y%m%d-%H%M%S).log"

# 实际执行体: 通过 wine-nobus 启动 (避免 mountmgr.sys 与宿主 udisks2 的
# D-Bus 系统总线信号线程锁反转死锁 -> prefix 永远「初始化中」)。
{
    echo "===== $(date '+%F %T') Origin 2025b 启动"
    echo "  prefix          : $prefix"
    echo "  wine            : $winebin/wine"
    echo "  显示驱动        : $graph_mode  (DISPLAY=${DISPLAY:-(已清除)} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-(无)})"
    echo "  EGL vendor files: ${__EGL_VENDOR_LIBRARY_FILENAMES:-(system default)}"
    echo "  MESA driver     : ${MESA_LOADER_DRIVER_OVERRIDE:-(autodetect)}"
    echo "  核数            : $(nproc 2>/dev/null)"
    echo "  MemoryMax       : ${mem_max}"
    echo "  ---"
} >> "$log_file" 2>/dev/null

cd "$exe_dir"

# ------------------------------------------------------------------
# ★ 虚拟桌面模式 (2026-12-07, 照搬 AutoCAD 同款解法) ★
# ------------------------------------------------------------------
# Origin 和 AutoCAD 一样, 直接 wine 启动时满屏/还原切换会触发
# winewayland calc_winpos 算错 client 矩形 -> 两张矛盾 surface ->
# 主线程自旋卡死。用 wine 虚拟桌面 (explorer /desktop=...) 启动,
# 让 wine 自己画真窗框和三按钮, 绕开 DWM 依赖。
#
# 默认启用。对比/回退: ORIGIN_NO_VDESK=1 origin2025b  (旧直接启动方式)
# 改桌面尺寸: ORIGIN_DESKTOP=1600x1000 origin2025b
#
# ★ 不要铺满整个显示器 ★
# 1920x1200 的虚拟桌面在 2560x1600 屏幕上贴近右边缘, 右上角还原按钮
# 的点会被 Wine 当成 HTCAPTION 拖动 (WM_SYSCOMMAND f012), 要点多次才
# 有一次命中 SC_RESTORE (f120)。用 1792x1120 (16:10, 比屏幕小一圈),
# 三按钮落在屏幕内部, 一次点击即可还原。
# 想恢复旧的满屏虚拟桌面: ORIGIN_DESKTOP=1920x1200 origin2025b
vd_size="${ORIGIN_DESKTOP:-1792x1120}"
if [[ "${ORIGIN_NO_VDESK:-0}" == "1" ]]; then
    vd_mode="off(直接启动)"
    vd_prefix=()
else
    vd_mode="on(${vd_size})"
    vd_prefix=(explorer "/desktop=Origin2025b,${vd_size}")
fi
echo "  虚拟桌面        : $vd_mode" >> "$log_file" 2>/dev/null

# 选执行体: 优先带 wine-nobus 的版本
if [[ -x "$HOME/.local/bin/wine-nobus" ]]; then
    runner=("$HOME/.local/bin/wine-nobus" "$winebin/wine" "${vd_prefix[@]}" Origin64.exe)
else
    runner=("$winebin/wine" "${vd_prefix[@]}" Origin64.exe)
fi

used_limit="无"
use_scope=0

# 先探测 systemd user bus 是否可用 —— 不能用「应用退出码」来判断,
# 因为应用被 OOM 杀掉时退出码也是非 0, 会被误当成 systemd-run 起不来,
# 从而在**没有内存保护**的情况下把 Origin 再跑一遍 (2026-12-07 实测踩过)。
if command -v systemd-run >/dev/null 2>&1 && [[ -z "${ORIGIN_NO_MEM_LIMIT:-}" ]]; then
    if systemd-run --user --scope --quiet true >/dev/null 2>&1; then
        use_scope=1
    else
        echo "[origin2025b] systemd user scope 不可用, 不设内存上限" >> "$log_file"
    fi
fi

if [[ $use_scope -eq 1 ]]; then
    # --scope 把整个进程组放进 transient scope, 内存上限对其内部所有进程生效。
    # 注意: 必须把 wine-nobus 包在 scope 里面, 否则 mountmgr.sys 与宿主 udisks2
    # 的 D-Bus 锁反转死锁会让 prefix 永远停在「初始化中」。
    used_limit="$mem_max"
    systemd-run --user --scope -p "MemoryMax=$mem_max" -p "MemorySwapMax=0" \
        "${runner[@]}" "$@" >> "$log_file" 2>&1
else
    "${runner[@]}" "$@" >> "$log_file" 2>&1
fi
rc=$?
echo "退出码: $rc  (内存上限: $used_limit, 日志: $log_file)"
exit $rc
