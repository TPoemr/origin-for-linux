# 排障手册

按**症状**索引。每条给出：现象 → 根因 → 处置。

---

## 症状一：Origin 启动后内存暴涨，十几秒被 OOM 杀掉

```
kernel: Memory cgroup out of memory: Killed process 153187 (Origin64.exe)
        total-vm:5320208kB, anon-rss:5092196kB
```

### 诊断

```bash
bash scripts/origin-dll-trace.sh
```

看 `import_dll` 错误数。**正常的 Origin 应该是 0。**

### 根因（按可能性排序）

| # | 根因 | 判据 | 处置 |
|---|---|---|---|
| 1 | `DllOverrides` 里 `"vcruntime140"=""` | 错误里反复出现 `Library VCRUNTIME140.dll ... not found` | 改成 `"native,builtin"` |
| 2 | 缺 UCRT API set 转发器 | `objdump -p system32/msvcp140.dll` 里有 `api-ms-win-crt-*` 而 prefix 里没有这些文件 | `bash scripts/install-ucrt-fwd.sh` |
| 3 | VC++ DLL 大小写不匹配 | 磁盘上是 `msvcp140.dll`，import 表要 `MSVCP140.dll` | `bash scripts/fix-vcxx-case.sh --apply` |

### 处置

```bash
bash scripts/install-ucrt-fwd.sh        # 修 1 + 2
bash scripts/fix-vcxx-case.sh --apply   # 修 3
bash scripts/origin-verify.sh           # 验证: 错误应为 0, 模块数应上百
```

**三个都是独立的检查点，任何一个没做都会重现症状。**

---

## 症状二：Origin 完全打不开，而且没有任何日志文件

### 判据

`~/.local/state/neutron-origin/` 下**没有新的** `origin-*.log`。

### 根因 A：启动脚本被 `set -e` 静默杀掉

```bash
set -euo pipefail
v=$(pgrep -x wineserver 2>/dev/null | head -1)   # 无匹配 → 返回 1 → 脚本退出
```

排查：

```bash
bash -x ~/.local/bin/origin2025b 2>&1 | tail -30
```

追踪会**戛然而止**，最后一行就是凶手。

处置：所有可能返回非零的命令都要 `|| true`，或改写成 `if cmd; then ...; fi`。

### 根因 B：陈旧 wineserver socket

```bash
ls /tmp/.wine-$(id -u)/server-*/
# 有 lock 但没有 socket 文件 → wineserver 已死, 是残留
```

新启动的 wine 会去连这个死掉的 socket → 卡住或失败。

处置：

```bash
for d in /tmp/.wine-$(id -u)/server-*; do
    [[ -S "$d/socket" ]] || rm -rf "$d"    # 有 socket = 还活着, 不能删
done
```

### 根因 C：`wineserver -k` 杀掉了刚启动的 Origin

`wineserver -k` 终止该 prefix 下的**所有**进程。**不要在启动器里做这件事。**

---

## 症状三：界面是英文（但注册表里明明是中文）

### 诊断

```bash
bash scripts/origin-lang.sh
```

三处都要看：

1. wineserver 进程的 `LC_ALL`/`LANG`
2. `user.reg` 的 `[Control Panel\International]` → `sLanguage` / `LocaleName`
3. `user.reg` 的 `[Software\OriginLab\Origin 10.2b\International]` → `LC`

### 根因

wineserver 是长驻的，继承的是**它自己被启动时**的环境。COM/automation 拉起的 Origin 会继承它，并占住单实例位置。

### 处置

**最快的**：点试用对话框右下角的「简体中文」，Origin 会把正确的 LC 写回注册表。

**命令行的**：

```bash
# 关掉 Origin 之后
bash scripts/origin-lang.sh --fix
bash scripts/launch-origin2025b.sh
```

---

## 症状四：中文显示成方框 / 问号

见 [autocad-for-linux](https://github.com/TPoemr/autocad-for-linux) 的字体章节 —— 修的是同一套东西（wine 的字体替换链 + `HKLM\...\Fonts` 注册表 + 中文字体包）。

Origin 用的是 DirectWrite/Qt 排版，对字体链比 AutoCAD 更敏感。

---

## 症状五：图形区一片黑 / 窗口空白

### 检查 GPU 状态

```bash
lspci -nnk | grep -A3 -i "VGA\|3D controller"
ls /dev/nvidia* 2>/dev/null
```

如果 NVIDIA 被 vfio-pci 占用（`Kernel driver in use: vfio-pci` 且没有 `/dev/nvidia*`），wine 只能用 Mesa 软件光栅化。

### 检查 EGL / 显示驱动

启动器日志里会打印：

```
显示驱动        : wayland  (DISPLAY=(已清除) WAYLAND_DISPLAY=wayland-0)
EGL vendor files: (system default)
MESA driver     : (autodetect)
```

如果 `DISPLAY` 没被清掉而会话是 wayland，wine 会同时尝试 X11 和 Wayland → 各种怪问题。

---

## 症状六：`import_dll` 错误为 0，但 Origin 还是不正常

### 先看模块数

```bash
bash scripts/origin-verify.sh
```

| 模块数 | 含义 |
|---|---|
| < 10 | 刚启动就挂了 |
| 40 左右 | 卡在依赖加载（就是本次的故障形态） |
| 100+ | 依赖加载正常，问题在别处 |

### 再跑功能自测

```bash
bash scripts/origin-selftest.sh
```

**如果自动触发不生效，手动更可靠** —— Origin 窗口 →「脚本窗口」→ 新建 → 粘贴：

```python
exec(open(r'C:\Program Files\OriginLab\Origin2025b\origin_selftest.cpp',encoding='utf-8').read())
```

报告在 `~/.local/state/neutron-origin/selftest-report.txt`。

---

## 通用排查手法

### 用「日志对照法」缩小范围

```
Loaded L"...\\ucrtbase.dll"  ... : native     ← 加载成功
Loaded L"...\\USER32.dll"    ... : builtin
err:import_dll Library X (needed by Y) not found    ← 完全没有 Loaded 记录
```

**有 Loaded = 成功；只有 not found = 在依赖解析阶段就挂了。**

### 用探针区分「没执行」和「执行了但失败」

自动化跑脚本时，"没产出文件"有两种可能。在脚本**任何 import 之前**写一个 marker 文件来区分。

### 统计错误要按 PID 分组

wine 多个进程写同一份日志。统计总错误数会被服务进程的噪音误导。

**判断成败看「Origin 加载了多少模块」和「进程是否真的启动」，不要只看错误数。**

### 官方 bug tracker 是最好的资料源

本次的核心修复在 [Wine Bug 39437](https://bugs.winehq.org/show_bug.cgi?id=39437) 和 [Bug 40905](https://bugs.winehq.org/show_bug.cgi?id=40905) 里有明确方案，winetricks 的 `vcrun2015` verb 里就是完整实现。

**动手实验之前先去查。**

### 沙箱不是桌面

AI 助手在沙箱里可能根本跑不起来被测程序（本次 wine 在沙箱里 `wineboot` 完全静默失败，连 prefix 都建不出来）。此时在沙箱里跑测试得出的结论**全部无效**。

用宿主机的 `journalctl` / `journalctl -k` 交叉验证。

---

## 症状：满屏/虚拟桌面点「还原」要点很多次才生效

### 判据

开 `WINEDEBUG=+win,+user32` 后，点在右上角还原按钮上的事件是：

- `WM_SYSCOMMAND f012`：`SC_MOVE + HTCAPTION`，Wine 只当成拖动标题栏；
- 要点若干次，偶尔出现一次 `WM_SYSCOMMAND f120`（`SC_RESTORE`）才真正还原。

### 根因

虚拟桌面设成 `1920x1200` 时，在 `2560x1600` 屏幕上其右边缘贴近屏幕边缘。
鼠标落到 Wine 坐标 `x=1919` 时，命中测试把按钮区域判成标题栏而不是按钮。

### 处置

把虚拟桌面改成比屏幕小一圈（默认 `1792x1120`，16:10）：

```bash
# 已写进启动器默认值；临时改回旧行为：
ORIGIN_DESKTOP=1920x1200 origin2025b

# 改成其他尺寸：
ORIGIN_DESKTOP=1600x1000 origin2025b
```

这样右上角三按钮落在屏幕内部，一次点击即可命中 `SC_RESTORE`。

---

## 关键路径速查

| 用途 | 路径 |
|---|---|
| prefix | `~/.local/share/neutron/prefixes/origin2025b` |
| 程序本体 | `drive_c/Program Files/OriginLab/Origin2025b` |
| Python 包 | `drive_c/ProgramData/OriginLab/102b/PyPackage/Py3` |
| 启动日志 | `~/.local/state/neutron-origin/origin-*.log` |
| DLL 加载日志 | `~/.local/state/neutron-origin/loaddll-*.log` |
| 自测报告 | `~/.local/state/neutron-origin/selftest-report.txt` |
| 用户注册表 | `prefix/user.reg` |
| wine 运行时 | `/run/media/<外置盘>/winer/neutron-deploy/xdg/data/neutron/runtimes/neutron-wine-11.10-240` |
