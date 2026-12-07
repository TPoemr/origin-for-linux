#!/usr/bin/env bash
# fix-vcxx-case.sh —— 修复 Origin prefix 里 VC++ 运行库的大小写缺失
#
# 用法:
#   bash ~/.local/bin/fix-vcxx-case.sh            # 只报告
#   bash ~/.local/bin/fix-vcxx-case.sh --apply    # 建硬链接
#
# ------------------------------------------------------------------
# 为什么需要
# ------------------------------------------------------------------
# Origin 的 DLL 导入表用的是**大写**的 VC++ 运行库名:
#     msvcp140.dll  ->  import "VCRUNTIME140.dll", "VCRUNTIME140_1.dll"
# 而 prefix 在 ext4 上(**大小写敏感**), Neutron provision / vcredist 放进去的
# 文件全是小写:
#     system32/msvcp140.dll, system32/vcruntime140.dll, ...
# => wine 按精确大小写找不到, 日志里刷屏:
#     err:module:import_dll Library VCRUNTIME140.dll
#                          (which is needed by L"C:\\windows\\system32\\MSVCP140.dll") not found
#     (实测一次启动出现 4123 次)
# => MSVCP140.dll 加载失败, 于是 OStrings.dll / ocUtils.dll / Outl.dll /
#    opencv_*.dll / mfc140u.dll 全部级联失败。
#    Origin 反复重试加载, 每次在 wine 的 loader 里分配大量内存,
#    堆以约 850 MiB/秒 线性增长, 十几秒后被 OOM killer 杀掉。
#
# 为什么 AutoCAD / Photoshop 没这问题:
# 它们的依赖链里没有对大写 VC++ 名的引用(或自带了一套大小写匹配的 DLL)。
#
# ------------------------------------------------------------------
# 做法
# ------------------------------------------------------------------
# 在 system32 / syswow64 里为每个小写文件建一个**大写名的硬链接**:
# 硬链接不占额外空间, 且两个名字指向同一个 inode, 内容永远一致。
set -uo pipefail

prefix="${ORIGIN_PREFIX:-$HOME/.local/share/neutron/prefixes/origin2025b}"
apply=0
[[ "${1:-}" == "--apply" ]] && apply=1

# 小写名 : 大写名
PAIRS=(
    "vcruntime140.dll:VCRUNTIME140.dll"
    "vcruntime140_1.dll:VCRUNTIME140_1.dll"
    "vcruntime140_threads.dll:VCRUNTIME140_THREADS.dll"
    "vcruntime140_clr0400.dll:VCRUNTIME140_CLR0400.dll"
    "msvcp140.dll:MSVCP140.dll"
    "msvcp140_1.dll:MSVCP140_1.dll"
    "msvcp140_2.dll:MSVCP140_2.dll"
    "msvcp140_atomic_wait.dll:MSVCP140_ATOMIC_WAIT.dll"
    "msvcp140_codecvt_ids.dll:MSVCP140_CODECVT_IDS.dll"
    "msvcp140_clr0400.dll:MSVCP140_CLR0400.dll"
    "concrt140.dll:CONCRT140.dll"
    "vcomp140.dll:VCOMP140.dll"
    "vccorlib140.dll:VCCORLIB140.dll"
    "vcamp140.dll:VCAMP140.dll"
)

echo "=== Origin prefix 的 VC++ 大小写检查 ==="
echo "  prefix: $prefix"
echo

total_fix=0
total_skip=0
for scope in system32 syswow64; do
    d="$prefix/drive_c/windows/$scope"
    echo "--- $scope"
    [[ -d "$d" ]] || { echo "  (目录不存在)"; continue; }
    for pair in "${PAIRS[@]}"; do
        src="${pair%%:*}"
        dst="${pair##*:}"
        if [[ ! -f "$d/$src" ]]; then
            continue                       # 源文件本来就没有, 跳过
        fi
        if [[ -e "$d/$dst" ]]; then
            total_skip=$((total_skip+1))
            continue
        fi
        if [[ $apply -eq 1 ]]; then
            if ln "$d/$src" "$d/$dst" 2>/dev/null; then
                echo "  ✅ $dst  ->  $src"
                total_fix=$((total_fix+1))
            else
                echo "  ❌ $dst (硬链接失败)"
            fi
        else
            echo "  · 需要 $dst  ->  $src"
            total_fix=$((total_fix+1))
        fi
    done
done

echo
if [[ $apply -eq 1 ]]; then
    echo "已建 $total_fix 个硬链接, $total_skip 个已存在。"
    echo
    echo "下一步: 还需要让 wine 对这些 DLL 走 native。"
    echo "  启动器 ~/.local/bin/origin2025b 里已设置 WINEDLLOVERRIDES 覆盖 VC++ 系列。"
    echo "  直接启动验证:"
    echo "    ~/.local/bin/origin2025b"
else
    echo "需要 $total_fix 个大写名硬链接 ($total_skip 个已存在)。"
    echo "执行下面这条来创建:"
    echo "  bash ~/.local/bin/fix-vcxx-case.sh --apply"
fi
