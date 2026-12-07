#!/usr/bin/env bash
# _neutron_env.sh —— 公共环境探测 (被其它脚本 source)
#
# 提供:
#   NEUTRON_ROOT   Neutron 部署根目录
#   WIN_BIN        wine / wineserver 所在目录
#   LIB32          32 位库目录 (lib32root/usr/lib32)
#   PREFIX_DIR     Origin prefix 路径
#   RUNTIME_VER    wine 运行时版本号
#   EXE_DIR        Origin 程序目录
#
# 探测顺序:
#   1) 环境变量 NEUTRON_ROOT / ORIGIN_PREFIX
#   2) ~/.local/share/neutron
#   3) /run/media/*/winer/neutron-deploy      (外置盘部署, 最常见)
#   4) ~/winer/neutron-deploy
#   5) 全盘 find 一个 neutron-deploy 目录
#
# 用法:  source "$(dirname "$0")/_neutron_env.sh"

# ---- prefix ----
PREFIX_DIR="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
APP_NAME="${ORIGIN_APP:-origin2025b}"

# ---- 找 Neutron 部署根 (必须是**含运行时**的那个目录) ----
# 注意: ~/.local/share/neutron 是**用户数据**目录(prefix 放这),
#       运行时(runtimes)在**部署**目录里, 两者可能不在一处, 也可能分属不同卷。
_has_runtime() {
    [[ -n "$1" && -d "$1/xdg/data/neutron/runtimes" ]] && \
        ls "$1/xdg/data/neutron/runtimes" 2>/dev/null | grep -q neutron-wine
}

_find_neutron_root() {
    local c
    # 1) 显式指定
    if _has_runtime "${NEUTRON_ROOT:-}"; then echo "$NEUTRON_ROOT"; return; fi
    # 2) 用户数据目录旁边(某些部署方式把两者放一起)
    for c in "$HOME/.local/share/neutron" "$HOME/.local/share/neutron/neutron-deploy"; do
        _has_runtime "$c" && { echo "$c"; return; }
    done
    # 3) 外置盘 (Neutron 部署介质常挂在 /run/media/<label>/winer/neutron-deploy)
    for c in /run/media/*/winer/neutron-deploy /media/*/winer/neutron-deploy \
             /run/media/*/neutron-deploy /media/*/neutron-deploy; do
        _has_runtime "$c" && { echo "$c"; return; }
    done
    # 4) 家目录
    for c in "$HOME/winer/neutron-deploy" "$HOME/neutron-deploy"; do
        _has_runtime "$c" && { echo "$c"; return; }
    done
    # 5) 兜底: 全盘找
    c=$(find /run/media /media "$HOME" -maxdepth 6 -type d -name neutron-deploy 2>/dev/null | head -1)
    [[ -n "$c" ]] && { echo "$c"; return; }
    echo ""
}

NEUTRON_ROOT="$(_find_neutron_root)"
export NEUTRON_ROOT

# Neutron 的运行时在 <root>/xdg/data/neutron/runtimes/neutron-wine-<ver>/
RUNTIME_VER="${NEUTRON_WINE_VERSION:-}"
if [[ -z "$RUNTIME_VER" && -n "$NEUTRON_ROOT" ]]; then
    # 注意: 版本号里带短横线, 如 "11.10-240" —— 用前缀剥离而不是正则截数字
    RUNTIME_VER=$(ls "$NEUTRON_ROOT"/xdg/data/neutron/runtimes/ 2>/dev/null \
                  | grep '^neutron-wine-' | head -1 | sed 's/^neutron-wine-//')
fi
export RUNTIME_VER

if [[ -n "$NEUTRON_ROOT" && -n "$RUNTIME_VER" ]]; then
    RUNTIME_DIR="$NEUTRON_ROOT/xdg/data/neutron/runtimes/neutron-wine-$RUNTIME_VER"
    WIN_BIN="$RUNTIME_DIR/bin"
    WIN_LIB="$RUNTIME_DIR/lib/wine"
else
    RUNTIME_DIR=""
    WIN_BIN=""
    WIN_LIB=""
fi
export RUNTIME_DIR WIN_BIN WIN_LIB

# ---- 32 位库 (wine 的 32 位侧需要) ----
_find_lib32() {
    local c
    for c in "$NEUTRON_ROOT/lib32root/usr/lib32" \
             "$NEUTRON_ROOT/../neutron-deploy/lib32root/usr/lib32" \
             "$NEUTRON_ROOT/lib32root/usr/lib"; do
        [[ -f "$c/libfreetype.so" ]] && { echo "$c"; return; }
    done
    echo ""
}
LIB32="$(_find_lib32)"
export LIB32

# ---- Origin 程序目录 ----
# prefix 名通常是 origin2025b, 但安装目录是 Origin2025b (大小写不同),
# 所以这里不去猜名字, 而是在 Program Files/OriginLab/ 下找含 Origin64.exe 的那个。
EXE_DIR=""
_labroot="$PREFIX_DIR/drive_c/Program Files/OriginLab"
for _d in "$_labroot/$APP_NAME" "$_labroot/Origin$APP_NAME" "$_labroot"/*; do
    [[ -d "$_d" ]] || continue
    if [[ -f "$_d/Origin64.exe" ]]; then EXE_DIR="$_d"; break; fi
done
[[ -z "$EXE_DIR" && -d "$_labroot" ]] && EXE_DIR="$_labroot/${APP_NAME^}"
export EXE_DIR

# ---- 便捷函数 ----
neutron_require() {
    if [[ -z "$NEUTRON_ROOT" || ! -x "$WIN_BIN/wine" ]]; then
        echo "找不到 Neutron 运行时。" >&2
        echo "  请设置 NEUTRON_ROOT 指向 Neutron 部署目录, 例如:" >&2
        echo "    export NEUTRON_ROOT=/run/media/<卷标>/winer/neutron-deploy" >&2
        exit 1
    fi
}
