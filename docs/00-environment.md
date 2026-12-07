# 环境

## 硬件与驱动

| 项 | 值 | 备注 |
|---|---|---|
| 发行版 | Arch Linux | Wayland 会话 |
| 核显 | AMD Radeon Vega (Cezanne) | `amdgpu` 正常，**实际使用的 GPU** |
| 独显 | NVIDIA GTX 1650 Mobile | **被 vfio-pci 直通占用** → `/dev/nvidia*` 不存在，nvidia 模块未加载 |
| Mesa | 26.3.1 (`libgallium-26.3.1`) | Origin 走软件光栅化 |

### 独显被 vfio 占用意味着什么

```
$ lspci -nnk | grep -A3 "3D controller"
01:00.0 3D controller [0302]: NVIDIA Corporation TU117M [GeForce GTX 1650 Mobile]
	Kernel driver in use: vfio-pci
	Kernel modules: nouveau, nvidia_drm, nvidia
05:00.0 VGA compatible controller [0300]: Advanced Micro Devices, Cezanne
	Kernel driver in use: amdgpu
```

后果：

- wine 的 NVIDIA GL 驱动**不可用**（没有 `/dev/nvidia*` 设备节点）
- 只能走 Mesa 的 `llvmpipe` / `zink` 软件路径
- 3D 曲面图、复杂 2D 渲染会明显偏慢
- 内核日志里会反复出现 `NVRM: GPU 0000:01:00.0 is already bound to vfio-pci` —— **这是正常现象，不是错误**

如果需要硬件加速，得在 BIOS/PCIe 设置里把独显从 vfio 直通里摘出来。

## Neutron

Neutron 是 Frogging-Family 的 wine 发行版（基于 wine-tkg）。本文档使用的运行时：

```
neutron-wine-11.10-240
```

路径约定：

```
~/.local/share/neutron/                         # 用户数据
~/.local/share/neutron/prefixes/origin2025b/     # prefix
/run/media/<外置盘>/winer/neutron-deploy/        # 运行时（部署介质）
```

### 定制 wine 的几个关键差异

**1. ntdll 里没有 API set 映射**

```
$ strings ntdll.dll | grep -c "api-ms-win-crt"   # → 0
$ strings ntdll.dll | grep -c "api-ms-win-core"   # → 0
```

原生 Windows 依赖 `api-ms-win-crt-*` / `api-ms-win-core-*` 这套 API set 转发器。
Neutron 把 `ucrtbase.dll` 换成了精简版（只需要 `KERNEL32.dll`），但**没有**提供转发器 DLL。

→ 任何依赖这些 API set 的**原生** Windows DLL 都会加载失败。Origin 的 VC++ 运行库正好在内。

**2. `ucrtbase.dll` 是精简版**

```
system32/ucrtbase.dll       122 KB  →  只需要 KERNEL32.dll
system32/ucrtbase_orig.dll  986 KB  →  微软原版, 需要 25 个 api-ms-win-core-*
```

**3. `DllOverrides` 里有一批无效的 `*xxx` 条目**

```
"*concrt140"="native,builtin"     ← 通配写法, 匹配不到任何 DLL 名
"*msvcp140"="native,builtin"
"*vcruntime140"="native,builtin"
```

wine 的 override 匹配不吃**前导** `*`（通配是后缀式 `name*`）。这批条目全部无效。

**4. 内置的 `WINEDLLOVERRIDES`**

Neutron 源码第 102 行：

```python
WINEDLLOVERRIDES = "ucrtbase=n,b;dwrite=b"
```

只覆盖 `ucrtbase` 和 `dwrite`，**VC++ 完全不覆盖**。

## prefix 结构

```
~/.local/share/neutron/prefixes/origin2025b/
├── drive_c/
│   ├── Program Files/OriginLab/Origin2025b/        # 程序本体 (167 个 DLL)
│   ├── ProgramData/OriginLab/102b/
│   │   ├── PyPackage/Py3/                           # originpro 1.1.11 / numpy 2.2.6 / pandas 3.1.2
│   │   ├── Localization/{C,E,G,J}/                  # C=简中 E=英 G=德 J=日
│   │   └── Origin/Startup/                          # 启动脚本目录(实测不会被自动执行)
│   ├── users/ZY/Documents/OriginLab/用户文件/       # Origin 的用户文件目录
│   └── windows/
│       ├── system32/    # 64 位 DLL + 15 个 api-ms-win-crt + 25 个 api-ms-win-core
│       └── syswow64/    # 32 位 DLL + 15 个 api-ms-win-crt
├── user.reg          # HKCU\Software\*, HKCU\Control Panel\*
├── userdef.reg       # HKCU 默认值
├── system.reg        # HKLM\*
└── neutron-natives-staged.json   # Neutron 记录哪些 DLL 被设为 native
```

### 注册表里几个与本问题相关的段

```
user.reg  [Software\Wine\DllOverrides]                        # DLL 加载策略
user.reg  [Software\OriginLab\Origin 10.2b\International]     # Origin 界面语言 LC
user.reg  [Control Panel\International]                        # wine 层 locale
user.reg  [Software\Classes\Origin.Application]                # COM 注册
```

### `neutron-natives-staged.json`

Neutron 记录它把哪些 DLL 设成了 native：

```json
{"format": 1, "runtime": "neutron-wine-11.10-240",
 "files": [
   {"path": "system32/ucrtbase.dll", "sha256": "...", "override": {"*ucrtbase": "native,builtin"}},
   {"path": "system32/d3d11.dll",   "sha256": "...", "override": {"d3d11": "native"}},
   ...
 ]}
```

**VC++ 不在这个列表里** —— 这是 Neutron 的既定假设（VC++ 由 vcredist 提供、用 builtin 即可）。而这个假设在本 prefix 上不成立。

## 显示驱动

Neutron 的 patched wine 有原生 Wayland 驱动（`winewayland`），源码注释：

> every graphics fix so far lives in winewayland
> X11 support is experimental

`apply_session_display()` 在 wayland 模式下会 **pop 掉 `DISPLAY`**，只留 `WAYLAND_DISPLAY`。启动器必须对齐这个行为：

```bash
if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
    unset DISPLAY
    export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
else
    export DISPLAY="${DISPLAY:-:0}"
fi
```

## wine-nobus

Neutron 的 wine 在启动 prefix 时，`mountmgr.sys` 会同时：

1. 主线程处理 MOUNTMGR 的 IOCTL（持有 `device_section` 临界区）
2. udisks2 线程接收 D-Bus 系统总线的属性变更信号（bluez / UPower / NetworkManager / udisks2 都在刷事件）

两者互相等待 → **锁反转死锁**，线程 100% 占满 CPU，prefix 的"启动完成"事件永远不置位。于是 `wineboot` 卡在 `anon_pipe_read`，任何 wine 程序都停在启动阶段。

`scripts/wine-nobus` 把 `/run/dbus` 用空 tmpfs 遮住，绕开这条路径：

```bash
unshare -Ur -m sh -c 'mount -t tmpfs none /run/dbus 2>/dev/null || true; exec "$@"' sh "$@"
```

## 内存上限

用 systemd user scope 限制 Origin 的内存，防止它把整机拖垮：

```bash
systemd-run --user --scope -p "MemoryMax=6G" -p "MemorySwapMax=0" <runner...>
```

**注意**：探测 scope 是否可用要用 `systemd-run --user --scope --quiet true`（真的起一个空 scope 再退出），而不是 `systemd-run --user --scope --quiet true` —— 后者会把 `true` 当成要运行的命令，语义完全不同。
