# Origin 2025b on Linux（经 Neutron / wine）

在 Arch Linux 上用 [Neutron](https://github.com/Frogging-Family/neutron)（基于 wine-tkg 的定制 wine 运行时）运行 OriginLab Origin 2025b。

> **本文档记录的是一次真实排障的完整过程。** 起因是 Origin 启动后内存以约 **850 MiB/秒** 线性增长，十几秒后被 OOM killer 杀掉。根因在 VC++ 运行库的 DLL 解析链上，与 Origin 自身、与渲染、与 EGL 都没关系。

## 目录

- [效果与现状](#效果与现状)
- [环境](#环境)
- [快速开始](#快速开始)
- [问题详解：850 MiB/秒 的内存暴涨](#问题详解850-mib秒-的内存暴涨)
- [踩坑清单](#踩坑清单)
- [脚本说明](#脚本说明)
- [排障方法论](#排障方法论)
- [已知未解决](#已知未解决)

## 效果与现状

| 项 | 状态 |
|---|---|
| Origin 2025b 启动 | ✅ 完整中文界面 |
| import_dll 错误数 | ✅ **0**（修复前 13175） |
| 启动加载模块数 | ✅ 116+（正常 Origin 数百个） |
| 启动内存峰值 | ✅ **533 MiB**（修复前 10432 MiB → OOM） |
| 绘图 / 3D 曲面图 / 拟合 | ✅ 正常 |
| Python（originpro 1.1.11） | ✅ 正常（numpy 2.2.6 / pandas 3.1.2） |
| 界面语言 | ⚠️ 见[坑六](#坑六界面语言取决于 wineserver 的环境不是注册表) |
| 许可 | ⚠️ 试用版，**7 天内**需联网激活 |

## 环境

- Arch Linux（Wayland 会话）
- Neutron CLI + 运行时 `neutron-wine-11.10-240`
- prefix：`~/.local/share/neutron/prefixes/origin2025b`
- **显卡**：AMD 核显 + NVIDIA 独显，NVIDIA 被 vfio 直通占用 → 走 Mesa 软件光栅化（`libgallium`），非硬件加速

## 快速开始

```bash
# 1. 装 Neutron（CLI + 运行时）—— 见 autocad-for-linux 的对应章节
neutron programs install
neutron runtimes install

# 2. 建 prefix 并装 Origin 2025b
neutron prefix create --app origin2025b
neutron programs install origin2025b

# 3. ★ 关键一步：补上 UCRT 的 API set 转发器 + 修正 DLL override
bash scripts/install-ucrt-fwd.sh

# 4. 补齐 VC++ 运行库的大小写变体
bash scripts/fix-vcxx-case.sh --apply

# 5. 启动
bash scripts/launch-origin2025b.sh
```

第 3、4 步**不能省** —— 缺任何一个，Origin 都会在十几秒内被 OOM 杀掉。

验证环境是否健康：

```bash
bash scripts/origin-audit.sh      # 静态审计，10 个大类，不启动 Origin
bash scripts/origin-verify.sh     # 实际启动一次，报模块数 / 错误数 / 内存峰值
```

## 问题详解：850 MiB/秒 的内存暴涨

### 现象

Origin 启动后，RSS 以约 850 MiB/秒 线性增长，十几秒后：

```
kernel: Memory cgroup out of memory: Killed process 153187 (Origin64.exe)
        total-vm:5320208kB, anon-rss:5092196kB
```

### 第一步：`WINEDEBUG=+loaddll` 抓现场

2.2 MB 的日志里，同一个错误刷了 **4123 次**：

```
err:module:import_dll Library VCRUNTIME140.dll  (which is needed by L"C:\\windows\\system32\\MSVCP140.dll") not found
err:module:import_dll Library vcruntime140.dll  (which is needed by L"C:\\windows\\system32\\VCRUNTIME140_1.dll") not found
err:module:import_dll Library VCRUNTIME140_1.dll (which is needed by L"C:\\windows\\system32\\MSVCP140.dll") not found
```

配套的统计脚本在 `scripts/origin-dll-trace.sh`。

### 第二步：画出级联失败链

```
MSVCP140.dll          加载失败（依赖 VCRUNTIME140.dll / VCRUNTIME140_1.dll）
  └─> OStrings.dll / ocUtils.dll / Outl.dll / opencv_core.dll
      / opencv_imgproc.dll / mfc140u.dll / OCefClient.dll ...
      全部 "not found"（它们本身大小写完全正确，是纯级联受害者）
```

Origin 的每个模块都加载失败 → **Origin 反复重试加载** → 每次重试在 wine 的 loader 里分配大量内存 → 堆线性增长。

### 第三步：为什么微软真品的 VC++ 加载不了

```
$ objdump -p system32/msvcp140.dll | grep "DLL Name"
	DLL Name: VCRUNTIME140.dll
	DLL Name: api-ms-win-crt-string-l1-1-0.dll
	DLL Name: api-ms-win-crt-heap-l1-1-0.dll
	DLL Name: api-ms-win-crt-locale-l1-1-0.dll
	DLL Name: api-ms-win-crt-runtime-l1-1-0.dll
	DLL Name: api-ms-win-crt-stdio-l1-1-0.dll
	... (共 12 个 api-ms-win-crt-*) ...
	DLL Name: KERNEL32.dll
```

**而这个 neutron 定制版 wine 的 ntdll 里没有任何 API set 映射：**

```
$ strings ntdll.dll | grep -c "api-ms-win-crt"    # → 0
$ strings ntdll.dll | grep -c "api-ms-win-core"    # → 0
```

这正是 Neutron 要把 `ucrtbase.dll` 换成精简版的原因：

```
system32/ucrtbase.dll       122 KB  →  只需要 KERNEL32.dll            ← Neutron 换的
system32/ucrtbase_orig.dll  986 KB  →  需要 25 个 api-ms-win-core-*   ← 微软原版
```

**但 `vcruntime140.dll` 依赖的是 `api-ms-win-crt-*`，同样解析不了** → 永远加载失败。

### 第四步：真正的决定性因素 —— 一个空的注册表条目

prefix 的 `user.reg` 里，Neutron 自带了这些条目：

```
"*concrt140"="native,builtin"
"*msvcp140"="native,builtin"
"*vcruntime140"="native,builtin"     ← 通配写法, 匹配不到任何 DLL 名
"vcruntime140"=""                    ← ★ 空值 = 移除 override = 走默认(builtin 优先)
```

- `"*xxx"` 这种前导通配在 wine 的 override 匹配里**不生效**
- `"vcruntime140"=""` 空字符串在 wine 里等于**删除该条目** → `vcruntime140` 走 builtin 优先 → neutron 定制 wine 的 builtin VC++ 链是断的 → 整条链失败

**改成 `native,builtin` 让 wine 去 prefix 找微软真品，问题当场解决。**

### 第五步：补上转发器（兜底）

依据 Wine 官方 bug tracker 的已知方案：

- [Bug 39437](https://bugs.winehq.org/show_bug.cgi?id=39437)：把 `msvcp140.dll` / `vcruntime140.dll` / `ucrtbase.dll` **以及 `api-ms-win-crt-*.dll`** 放进 `system32` 并全部设为 native
- [Bug 40905](https://bugs.winehq.org/show_bug.cgi?id=40905)：有效的 override 组合是 `api-ms-win-crt-runtime-l1-1-0.dll`、`api-ms-win-crt-stdio-l1-1-0.dll`、`ucrtbase`、`vcruntime140`

`scripts/install-ucrt-fwd.sh` 从微软官方 `vc_redist` 里提取这 47 个 DLL 装进 prefix：

```bash
cabextract -F 'a10' vc_redist.x64.exe     # ★ 必须两层, payload 叫 a10 不是 u0
cabextract -d out out/a10                  # 47 个: 15 api-ms-win-crt + 25 api-ms-win-core + 7 个 VC++
```

## 踩坑清单

### 坑一：`"vcruntime140"=""` 一个空条目毁掉整条 VC++ 链

wine 的 `DllOverrides` 里，**空字符串等于"删除该条目"**，不是"用默认"。于是 `vcruntime140` 走 builtin 优先，而 neutron 定制 wine 的 builtin VC++ 加载链不成立。

```diff
- "vcruntime140"=""
+ "vcruntime140"="native,builtin"
```

### 坑二：wine 的 override 不吃前导 `*`

`"*vcruntime140"="native,builtin"` 这种写法**匹配不到任何 DLL 名**。wine 的通配是**后缀**式（`msvcp140*`）。Neutron 默认写的那批 `*xxx` 条目全是无效的。

排查这类问题**必须逐条核对**注册表，而不是看"有 override 就行了"。

### 坑三：`wine cmd /c` 一条命令能毁掉整个 prefix

wine 会把 `C:\` 映射到 prefix 的 `drive_c`；但 `Z:` 映射的是 **Unix 根 `/`**。

- prefix 内的文件 → `C:\...`
- 宿主上的文件 → `Z:\home\...`

写错的话，脚本会往 `/Program Files/...` 之类的路径去写，然后报"找不到文件"。

### 坑四：`cabextract` 要两层

微软的 `vc_redist.exe` 是 WiX Burn bundle。直接 `cabextract vc_redist.exe` 得到的是一堆 `u0`/`u1` 的壳，**真正的 payload 叫 `a10`**：

```bash
cabextract -F 'a10' vc_redist.x64.exe   # 第一层
cabextract -d out out/a10                # 第二层, 才是 47 个 DLL
```

### 坑五：wine 加载 native DLL 找不到 ≠ 文件不存在

wine 的 `import_dll` 报 "not found" 有两种含义：

1. 真的找不到文件
2. **依赖链断了**（native 和 builtin 都加载失败）

**日志里 "api-ms-win-crt 出现 0 次" 是关键信号** —— 说明根本没走到依赖解析那一步，别再去查转发器装没装。

### 坑六：界面语言取决于 wineserver 的环境，不是注册表

Origin 的语言设置有三处，注册表里两处都是中文：

```
user.reg  [Software\OriginLab\Origin 10.2b\International]
   "LC"=dword:00000005
   "Path"="C:\users\ZY\Documents\OriginLab\用户文件\"      ← 中文名
user.reg  [Control Panel\International]
   "sLanguage"="CHS"   "LocaleName"="zh-CN"
```

但界面却是英文 —— 因为 **wineserver 是长驻的，继承的是它自己被启动时的环境**。COM/automation 拉起的 Origin 会继承它，并占住单实例位置。

```bash
bash scripts/origin-lang.sh          # 诊断三处
bash scripts/origin-lang.sh --fix    # 关掉实例 + 重启 wineserver
```

**最快的办法**：点试用对话框右下角的「简体中文」，Origin 会把正确的 LC 写回注册表。

### 坑七：`set -euo pipefail` 会让脚本静默自杀

```bash
set -euo pipefail
ws_pid=$(pgrep -x wineserver 2>/dev/null | head -1)   # 无匹配 → 返回 1
# → pipefail 让 pipeline 返回 1 → set -e 让脚本当场退出
# → 表现为「应用打不开，而且连日志文件都不产生」
```

**任何可能返回非零的正常情况都必须显式兜住**：

| 命令 | 什么时候返回非零 |
|---|---|
| `pgrep` / `pgrep -x` | 无匹配 |
| `grep` | 无匹配 |
| `find` | 路径不存在 |
| `rm` | 失败 |

```bash
ws_pid=$(pgrep -x wineserver 2>/dev/null | head -1 || true)
rm -rf "$d" && echo "..."      # ← rm 失败时整行非零, 同样自杀
if rm -rf "$d"; then echo "..."; fi    # ← 应该这样写
```

### 坑八：`wineserver -k` 会杀掉 prefix 下的一切

`wineserver -k` 终止该 prefix 的**所有**进程（包括刚启动的 Origin），并且会留下 `/tmp/.wine-<uid>/server-*/` 残留目录。下次启动时 wine 去连这个死掉的 socket → **应用打不开**。

```bash
# 判断残留: 有 socket 文件 = wineserver 还活着, 不能删
[[ -S "$d/socket" ]] || rm -rf "$d"
```

**不要在启动器里做杀进程的动作。**

### 坑九：wine 的注册表分散在三个文件里

| 文件 | 内容 |
|---|---|
| `user.reg` | `HKCU\Software\*`、`HKCU\Control Panel\*` |
| `userdef.reg` | HKCU 的默认值 |
| `system.reg` | `HKLM\*` |

查任何东西都要**三个文件一起搜**，否则会误判"不存在"。

另外 `.reg` 里段名的每个分隔符都是**双反斜杠**（`[Software\\Wine\\DllOverrides]`），用正则查时要写够转义。

### 坑十：`import_dll` 的错误要按 PID 分组看

wine 的多个进程会往同一份日志里写。只统计总错误数会被**服务进程的噪音**误导 —— 我曾在矩阵测试里连续三轮看着"错误数下降 89%"，实际上那几轮 **Origin 根本没启动**。

**关键健康指标是"Origin 加载了多少个模块"**，不是错误总数。

## 脚本说明

| 脚本 | 作用 |
|---|---|
| `launch-origin2025b.sh` | 启动器。处理 locale / 显示驱动 / 陈旧 socket / DLL override |
| `install-ucrt-fwd.sh` | ★ 从微软 vc_redist 提取 47 个 UCRT 转发器装进 prefix，并修正 `DllOverrides` |
| `fix-vcxx-case.sh` | 补齐 VC++ 运行库的大写名变体（wine 加载 native DLL 用精确文件名） |
| `origin-audit.sh` | 静态审计：prefix 完整性 / DLL override / 运行库文件 / 转发器 / 程序文件 / Python / .NET / 许可 / 资源 / 残留进程。**不需要启动 Origin** |
| `origin-verify.sh` | 实际启动一次，报 PID / **模块数** / import_dll 错误数 / 内存峰值 / VC++ 加载情况 |
| `origin-lang.sh` | 界面语言诊断（wineserver locale / wine locale / Origin LC） |
| `origin-dll-trace.sh` | 带 `WINEDEBUG=+loaddll` 抓 DLL 加载现场并统计 |
| `origin-mem-probe.sh` | 内存增长采样 |
| `origin-selftest.sh` / `.py` / `.vbs` | Origin 内嵌 Python 功能自测：originpro 导入 / 建表 / 线性拟合 / **3D 曲面图** / 保存与导出 |
| `wine-nobus` | 在遮住 `/run/dbus` 的命名空间里跑 wine，绕开 mountmgr 的锁反转死锁 |
| `experiments/` | 本次排查用过的实验脚本（矩阵式对比），保留供复现 |

## 排障方法论

### 用「日志对照法」缩小范围

同一个日志里对比这两行：

```
Loaded L"C:\\windows\\system32\\ucrtbase.dll"  at 00006FFFFF950000: native     ← 从 prefix 加载成功
Loaded L"C:\\windows\\system32\\USER32.dll"    at 00006FFFFF540000: builtin
err:import_dll Library VCRUNTIME140.dll (needed by MSVCP140.dll) not found      ← 完全没有 Loaded 记录
```

**有 Loaded 记录 = 加载成功（native/builtin）**；**没有 Loaded 只有 not found = 在依赖解析阶段就挂了**。

这一行对照直接把范围从"整个 VC++ 家族"缩到"VC++ 这一环"。

### 引入探针区分「没执行」和「执行了但失败」

自动化跑脚本时，"没产出文件"有两种可能：命令没生效，或脚本内部失败。

```vbs
' 探针: 先确认 COM → LabTalk → 文件写入 这条链是通的
oApp.Execute "type ""COM_PROBE_OK"" > """ & sProbe & """;"
```

Python 侧则在**任何 import 之前**先写一个 marker 文件：

```python
with open(MARKER, "w") as f:
    f.write("selftest script entered at %s\n" % time.strftime("%H:%M:%S"))
```

### 官方 bug tracker 是最好的资料源

这个问题在 Wine 的 bug tracker 里有明确的已知方案（Bug 39437 / 40905），并且 winetricks 的 `vcrun2015` verb 里就是完整实现：

```bash
w_override_dlls native,builtin api-ms-win-crt-private-l1-1-0 ... vcruntime140_1
w_try_cabextract --directory="${W_TMP}/win32" "${W_CACHE}/vc_redist.x86.exe" -F 'a10'
w_try_cabextract --directory="${W_SYSTEM32_DLLS}" "${W_TMP}/win32/a10" -F 'msvcp140.dll'
```

**在动手实验之前，先去官方 bug tracker 和成熟工具的源码里找现成方案。**

### 沙箱不是桌面

用 AI 助手排查时要注意：**沙箱里可能根本跑不起来被测程序**（本次 wine 在沙箱里 `wineboot` 完全静默失败），此时在沙箱里跑测试得出的结论全部无效。本文的结论都是通过**读宿主机的内核日志 / journalctl / 用户终端输出**交叉验证出来的。

## 已知未解决

- **许可**：装的是试用版，**7 天内**需联网激活到 OriginLab 许可服务器
- **渲染性能**：NVIDIA 被 vfio 直通，Origin 走 Mesa 软件光栅化，3D 曲面图偏慢
- **`origin-selftest.sh` 的 COM 自动化**：能触发但 `Execute()` 的 LabTalk 命令未确认生效；**手动在 Origin 的脚本窗口粘一行更可靠**：
  ```python
  exec(open(r'C:\Program Files\OriginLab\Origin2025b\origin_selftest.cpp',encoding='utf-8').read())
  ```
- **3D 曲面图的渲染质量**：在软件光栅化下未做细致评估
- **`neutron prefix provision` 不能在装好 VC++ 后再跑**：它会用 wine 的 builtin stub 覆盖 `vcruntime140_1.dll`，正是失败的一环

## 许可与免责

本仓库**不包含**任何 OriginLab 商业软件本体、安装介质或破解内容，只提供脚本与文档。Origin 是 OriginLab 的注册商标，请自行购买或获取合法的试用许可。
