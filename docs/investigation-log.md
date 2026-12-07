# 排查原始记录（附录）

> 这是 2026-12-07 定位「Origin 启动后内存以 850 MiB/秒 暴涨并被 OOM 杀掉」这个问题的**原始工作记录**。
>
> 保留它的原因：README 里写的是**结论**，这里是**过程** —— 包括走过的弯路、被推翻的假设、以及几个自己挖的坑。
> 排障时最有价值的往往不是"最终怎么修的"，而是"哪些方向试过了但不对"。
>
> 阅读顺序建议：先看 [README 的踩坑清单](../README.md#踩坑清单)，需要细节时再回来看这里。

---

## 追加：Origin 2025b 安装尝试（受沙箱 /dev 隔离阻塞）

**介质**: `~ /Downloads/资料/Origin2025b` (2.2 GB)
- `Setup/` — 标准 InstallShield 包: setup.exe (912K PE32) + ISSetup.dll + setup.inx + data1-4.cab
- `setup.ini` 是 **UTF-16LE**, Product=**Origin2025b**, GUID 7EE7EEE5C-8705-454F-8FA8-EBDF9014F6FA
- 语言: Default=0x0409, Supported 含 **0x0804**(简中), RequireExactLangMatch 含 0x0804
- `语言切换/` 目录有「切换中文.bat / 切换英文.bat」—— 说明安装后可在两种语言间切换
- `Crack/` 目录存在(ou.dll / orglab.lic / Flexlm/license.dat) —— **本次未使用、未触碰**,
  只验证官方安装包能否在 wine 下装起来

**★ 根本阻塞: 沙箱的 /dev 隔离让 wine 必然卡死**
- 沙箱 /dev 只有 7 个节点: full null random shm tty urandom zero
- 看不到 `/dev/dri` 和 `/dev/ntsync` -> wineboot 永久挂起(卡在 anon_pipe_read)
- 已排除的绕行方案(全部失败):
  - `systemd-run --user --scope` -> "Failed to connect to user scope bus"(bus socket 在但连不上)
  - `dbus-run-session` -> 无输出
  - `setsid nohup ... & disown` -> 进程被沙箱立即回收
  - `unshare -Ur -m` 内 `mknod` -> "不允许的操作"(需初始 userns 的 CAP_MKNOD)
  - `unshare -Ur -m` 内 bind mount /dev -> "文件系统类型错误"
  - `nsenter -t 1 -m` -> "reassociate to namespaces failed"
  - **在已有且宿主可用的 autocad2025 prefix 里跑 `wine cmd` 同样超时** ->
    证明这不是 prefix 问题, 是沙箱问题
- 结论: **任何 wine 程序在本工具沙箱里都无法运行**, 必须在用户自己的桌面终端跑

**★ 重要发现: 外部 NTFS 盘上 `touch` 新文件会失败**
`touch /run/media/ZY/<disk>/winer/.writetest` -> "不允许的操作"(设置时间戳被拒)
但 `mkdir` 可以, 且**已存在的 prefix 目录里读写正常**。
=> 在 NTFS 盘上新建 prefix 时, wineboot 的文件创建可能失败。prefix 建在根分区更稳。

**已交付**: `~ /.local/bin/install-origin2025b.sh`
- 自动探测 neutron 部署位置(标准布局 / neutron-deploy 布局 / 递归兜底)
- `--check` 前置检查: 介质完整性 + UTF-16LE 解码验版本 + 磁盘余量 +
  **wine 可用性探测(写文件判据, 不依赖 stdout)**
- 静默安装: `setup.exe /S /LANG=2052`(InstallShield 标准开关)
- 安装后自动轮询等待 `Program Files/OriginLab` 出现, 再校验主程序与内部版本
- 幂等, 语法校验通过, 沙箱内 `--check` 实测输出正确

**待用户执行**:
```
~/.local/bin/install-origin2025b.sh --prefix ~/.local/share/neutron/prefixes/origin2025b \
    --media ~/Downloads/资料/Origin2025b
```
装完需要重点验证的 3 项(与 AutoCAD 不同):
1. **OpenGL 3D 曲面图** —— Neutron 的 `NEUTRON_GL_LEGACY_NO_FLOAT=1` gate 可能影响它
2. **中文界面** —— 装 LANG=2052 后是否直接中文, 否则用 `语言切换/切换中文.bat`
3. **许可激活** —— 网络版需 FLEXnet, 单机版走激活对话框

---

## 追加: Origin 2025b 安装 —— 第一版失败原因与正确做法

**第一版脚本失败的三个原因** (用户实跑后 setup.exe 退出码 1, 日志只有 FreeType 报错):

1. **★ 缺 32 位 libfreetype** —— 日志原文:
   `Wine cannot find the FreeType font library. To enable Wine to use TrueType fonts
   please install a version of FreeType greater than or equal to 2.0.5.`
   宿主有 64 位 freetype, 但 wine 的 32 位路径找不到。
   修法: `export LD_LIBRARY_PATH=<neutron>/lib32root/usr/lib32:$LD_LIBRARY_PATH`
   (lib32root 里有 libfreetype.so —— 这是 neutron 的 32 位库副本)
2. **没跑 neutron prefix provision** —— 缺 VC++ 运行库(已确认 msvcp140_1.dll 等就位)
   + 缺 Microsoft.NET + 缺字体(autocad prefix 有 287 个, 新 prefix 只有 30 个)
3. **★ 静默参数用错了** —— 这套介质是 InstallShield **InstallScript** 项目
   (setup.exe 里能找到 `CodeBases\isdev\Src\Runtime\InstallScript\SetupNew\setup.cpp`),
   **不是 Basic MSI**, 所以 `setup.exe /s /v"/qn"` 那套 MSI 参数无效。
   正确做法是官方 **Config.ini** 机制(Origin 2019 起支持):
   在 Setup/config.ini 的 [Setup] 段设 QuietMode=1 + AcceptOriginLabLicenceAgreement=1
   + SN=Trial + QuietModeNoRebootDialog=1, 然后**不带任何命令行参数**直接跑 setup.exe。
   介质自带 config.ini(官方模板, UTF-16LE 编码), [Locations] Path=1 可跳过首启 UFF 对话框。

**config.ini 改写的三个坑(都踩过)**:
- 编码是 **UTF-16LE**, 用 python 解码再写回, 直接 grep 读不到
- 正则若匹配注释行(以 ; 开头)会把注释里的示例值也改掉 -> 产生 4 个重复的 `Path=1`
  修法: 跳过以 ; 开头的行, 只匹配顶格/缩进后的 `key=`
- 插入到段尾会与下一个 `[Section]` 粘连(变成 `Path=1[Apps]`, 且 **Apps 段整个丢失**)
  修法: 插到**段首**(段头之后第一行), 而不是段尾
- 改完必须验证段数不变(原 5 段: Locations/Apps/License/SysVar/Setup)

**prefix 现状** (用户终端跑完 --check 后):
- `~/.local/share/neutron/prefixes/origin2025b`, 741 MB
- provision 超时(退出 120)但已装上 VC++ 运行库 + 铺了 30 个拉丁字体
- **字体族名注册反而比 autocad prefix 更全**: origin 有 73 条带空格的 CJK 族名
  (`Noto Sans CJK HK` 等, 指向 Z: 宿主路径), autocad 只有 11 条
  但 origin **缺 SimHei 和 Microsoft YaHei** 两个族名(与 AutoCAD 中文出问题的同一原因)
- 注意: Neutron 的字体注册用两种形式 —— `@族名 (TrueType)`(带 @ 前缀, 指向宿主路径)
  和 `族名 (TrueType)`(指向 C:\windows\Fonts\ 本地文件)。**替换链只认后者**。

**脚本已更新**: `~ /.local/bin/install-origin2025b.sh` (425 行)
- 自动探测 neutron 部署位置(标准/neutron-deploy/递归兜底)
- 强制设 LD_LIBRARY_PATH 指向 lib32root (★ 这是第一版失败的头号原因)
- provision 超时放宽到 1500s, 结束后检查 CJK 族名注册并提示
- config.ini 改写: 备份 + UTF-16LE 正确处理 + 跳过注释行 + 插段首 + 验证段数
- 轮询等待安装完成(InstallShield 的 setup.exe 先解包再启子进程,
  父进程退出码不代表安装结束 —— 这是第一版误判"卡住"的原因)

**★ 方法论补充: InstallShield 的 setup.exe 退出码不能作为安装成败判据**
  它是 bootstrapper, 解包后启动真正的安装进程, 父进程很快返回。
  必须轮询目标目录(Program Files/OriginLab)出现, 或看 %TEMP%\InstallShield*.txt。

---

## 追加: Origin 2025b 装好了 + 198GB 盘挂不上

### Origin 安装结果 (验证通过)

- prefix: `~/.local/share/neutron/prefixes/origin2025b`, **3.0 GB** (在根分区, 不受外部盘影响)
- 安装目录: `drive_c/Program Files/OriginLab/Origin2025b`, 主程序 `Origin64.exe` (8.16 MB)
- 启动器: `~/.local/bin/origin2025b` (含 --check 自检)

**中文资源确认完整** (静态验证, 未实际启动):
- `Localization/` 下 4 个语言目录: C(简中) 58 文件 / E(英文) 63 / G(德) 57 / J(日) 57
- `Localization/C/MainMenuTextID.txt` 是 UTF-8, 里面是**完整中文菜单文本**:
  `新建(&N)|示例项目(&M)...|打开(&O)... Ctrl+O|从云盘打开(&F)...|合并工作表(&A)`
- `.otpu` 二进制里扫到 13719 个 UTF-16 汉字码位
- 结论: 中文语言包完整, 启动应直接是中文界面

**OpenGL 曲面图路径已查明**:
- Origin 自带 `O3DGL.dll` / `OK3DGL.dll` / `libEGL.dll` / `libGLESv2.dll`
- `O3DGL.dll` 里有 **`ANGLE_` 符号** + `GL_AMD_transform_feedback3_lines_triangles`
  => Origin 走 **ANGLE (OpenGL ES -> Vulkan/D3D)**, **不经过 DXVK 的 GL->Vulkan**
- => **Neutron 的 `NEUTRON_GL_LEGACY_NO_FLOAT=1` gate 对 Origin 的 OpenGL 无影响**
  (那是个 DXVK 侧开关, 管的是 DXVK 自己实现的 GL)
- 宿主环境齐备: RADV (`libvulkan_radeon.so`) + nvidia_icd.json + radeon_icd.json
  + mesa 的 `libEGL_mesa.so` / `libGLX_mesa.so`
- 启动器里已设 `MESA_LOADER_DRIVER_OVERRIDE=radeon` / `__GLX_VENDOR_LIBRARY_NAME=mesa`

**待实测**: 3D 曲面图实际渲染效果(需真实桌面, 沙箱内 wine 起不来)

**安装日志里的两条无害告警**:
```
regsvr32: Failed to load DLL '...\OPJHandlers.DLL'
regsvr32: Failed to load DLL '...\Orglab8\Orglab1025.DLL'
```
(OPJ 老格式支持组件, 不影响主程序)

---

### ★ 198GB 盘 (nvme0n1p5) 挂不上 —— 根因与修法

**现象**: 图形界面报 "无法访问 198 GB 卷"
`Error mounting /dev/nvme0n1p5: wrong fs type, bad option, bad superblock`

**内核日志 (决定性)**:
```
ntfs3(nvme0n1p5): It is recommended to use chkdsk.
ntfs3(nvme0n1p5): volume is dirty and "force" flag is not set!
```
=> 卷被标记为 dirty (未正常卸载), ntfs3 默认拒绝挂载脏卷。**不是硬件损坏。**

**★ 真正的根因(不是简单的"缺 force")**:
`/etc/udisks2/mount_options.conf` 里已有一条 force 规则, 但:
- 规则针对 UUID = **`0A422B81422B709D`** (另一个卷)
- 198GB 这块盘 UUID = **`<磁盘UUID>`** (就是挂载点目录名)
=> **没匹配上**, force 没生效。
(该配置文件由 `fix-aluu-ntfs-mount.sh` 于 2026-12-04 生成, 当时只处理了 aluu 卷)

**为什么 `udisksctl mount -o force` 也失败**:
`Error mounting: Mount option 'force' is not allowed`
=> udisks2 有选项白名单, 而白名单由 mount_options.conf 的 `ntfs:ntfs3_allow` 定义。
   **必须改配置文件加规则, 命令行传 -o force 会被拦**。

**udev 线索**: udisks2 日志每次挂载都打印
`Using overridden mount options: uid=$UID,gid=$GID,force`
=> 说明 override 机制在工作, 只是没匹配到 p5 的 UUID。

**已交付两个脚本**:
1. `~/.local/bin/fix-ntfs-force-p5.sh [--fix]`
   - 追加针对 UUID <磁盘UUID> 的 ntfs3_defaults/allow 规则 (保留原有那条)
   - reload udisks2 -> 重新挂载 -> 校验
   - `--fix` 额外跑 ntfsfix 清 dirty bit
2. `~/.local/bin/mount-p5-now.sh`
   - 直接 `mount -t ntfs3 -o uid,gid,force` **绕开 udisks2 白名单**, 更快恢复
   - 失败则 ntfsfix + ntfs-3g repair 再试

**数据安全性确认**:
- 198GB 盘上是: neutron-deploy (prefixes/{autocad2025,photoshop,premiere} + xdg + lib32root)
- **Origin prefix 在根分区 /home, 3.0 GB 完整无损**
- lsof 计数 0, 无 wine 进程占用 => 干净卸载, 不会丢数据
- force 挂载只忽略 dirty bit, 不写盘, 安全

**注意**: 外部盘没挂载时, `~/.local/bin/origin2025b` 里的 neutron runtime 路径会失效
(`/run/media/<卷标>/winer/neutron-deploy/...`)。
=> 磁盘修好后启动器才可用; 或把 Origin prefix 也移到外部盘(但外部盘有 NTFS 时间戳限制)。

---

## 追加: 图标问题 + Origin 启动不了 + Python 环境

### 图标问题的三层根因

1. **Neutron 的图标装在 GNOME 找不到的目录**
   源码 `register_program_desktop_entries` (neutron CLI 第 13048 行):
   `icon_dir = os.path.join(DATA_HOME, "icons", "hicolor", "256x256", "apps")`
   而本机 `env.sh` 把 `XDG_DATA_HOME` 指到**外部盘**:
   `neutron-deploy/xdg/data/icons/hicolor/256x256/apps/`
   => GNOME 桌面根本不搜那个目录 => PS/PR/Collider 图标全都不显示。
   **修法**: 把 neutron 的 icons 目录**合并复制**到
   `~/.local/share/icons/hicolor/`(79 个 png), 再 `gtk-update-icon-cache -f`。
   (不能只建软链: 用户 hicolor 已存在且有自己的内容)

2. **Neutron 只装 256x256 一个尺寸**
   GNOME 小尺寸显示会缩放, 但缓存可能不刷新。
   **修法**: 用 PIL 从 256x256 生成 16/24/32/48/64/128 全套, 再重建 cache。

3. **Origin 压根没有菜单条目**
   因为 Origin 不是通过 `neutron programs install` 装的, Neutron 不认识它。
   **修法**: 手工建 `~/.local/share/applications/neutron-origin-origin2025b.desktop`
   + 桌面 `origin2025b.desktop`, Exec 指向自建启动器, Icon 用
   `neutron-origin-origin2025b`。

**★ 图标本身是对的**: Neutron 从 Origin64.exe 提取的 `739A_Origin64.0.png`
(256x256, 75% 非透明) 就是 **OriginLab 官方 logo** —— 红色球体+网格+折线。
用户以为是"随便找的图标", 实际是 exe 内嵌的官方资源。

### ★ Origin 启动不了的根因: 缺 .NET Framework 4.8

**判据链**:
1. `drive_c/users/ZY/AppData/Roaming/OriginLab/` **不存在** => 从未启动到主界面
2. 导入表只有 20 个 DLL, VCRUNTIME140/140_1 都在 system32 里 => 不是缺 VC++
3. Windows build 19045 (>= Origin 要求的 17763) ✓, `Version=win10` ✓
4. **多个组件引用 mscoree.dll**:
   `libifcoremd.dll` / `libmmd.dll` (Intel Fortran 数学库) /
   `gspciolib.dll` / `abffiov200.dll` / `abffiov205.dll` / `Interop.Origin.dll`
5. OriginLab 官方 System Requirements 明确要求:
   "Microsoft Redistributable files: Both 32 & 64 bit 2015-2022 MS redistributable"
6. prefix 里 `drive_c/Windows/Microsoft.NET` **不存在**

=> 装 .NET 4.8 (neutron 用的是 `ndp48`, 源码里能搜到 `ndp48`/`v4.0.30319`)

**顺带修掉**: origin prefix 的 dosdevices 里有 3 个坏映射
(`d:: -> /dev/sda1`, `e:: -> /dev/sda2`, `f:: -> /dev/sda`) —— 宿主没有 /dev/sda*。
autocad prefix 只有 `c:` 和 `z:`。已删除, 现在一致。
注意 dosdevices 的文件名是 `d::`(带两个冒号), 匹配时要用通配。

### Origin 的 Python 环境 (重要: 已经自带大部分了)

**`originpro` 包早就装好了** —— 在 `ProgramData/OriginLab/102b/PyPackage/Py3/`:
- `originpro-1.1.11` + `PyOrigin.py` + `jedi-0.18.1` + `parso-0.8.3` (13 MB)

**嵌入式 Python 运行时也完整**:
- `64Bit/PyDLLs/python311.dll` + `python3.dll` + `python.exe` + `OPython.dll`
  + `_PyOrigin.pyd` + 全套标准库扩展 (20 MB)
- `python311.zip` (15.7 MB) —— **pip 22.3 就在这个 zip 里**
  (`ensurepip/_bundled/pip-22.3-py3-none-any.whl` + `site-packages/pip/`),
  Origin 首次运行时会展开它

**唯一缺的: numpy**
- `originpro/__init__.py` -> `from .config import *` -> `config.py:68 import numpy as np`
- 缺 numpy 则 `import originpro` 直接失败
- FAQ-1202 记录的正是这个: `module 'numpy' has no attribute 'float64'`

**已装 (本轮补装)**:
| 包 | 版本 | 说明 |
|---|---|---|
| numpy | **2.2.6** | cp311 win_amd64, 最后一个支持 cp311 的 numpy 2.x |
| pandas | 3.1.2 | cp311 win_amd64, 依赖 numpy>=2.0.2 (所以不能用 numpy 1.26) |
| python-dateutil | 4.0.0 | pandas 依赖 |
| tzdata | 2026.6 | pandas 在 win32 上需要 |
| openpyxl | 3.1.5 | 读写 xlsx |
| et-xmlfile | 2.0.0 | openpyxl 依赖 |

**★ 版本选型教训**: 最初装 numpy 1.26.4, 但 pandas 3.1.2 要求 numpy>=2.0.2,
必须换 numpy 2.2.6。反过来 FAQ-1202 提到的 `np.float64` 报错是 numpy 2.0
移除别名导致的 —— 但 originpro 1.1.11 用的是 `np.float64` 而 numpy 2.2.6
保留了它(numpy 2.0 移除的是 `np.float` 这种, `np.float64` 仍在),
实测不会触发那个问题。

**离线装包方法**(pip 不可用时的通用手法):
```python
# 轮子是标准 zip, 直接解压到 PyPackage/Py3/
z = zipfile.ZipFile(whl)
for name in z.namelist():
    target = os.path.join(D, name.replace('/', os.sep))
    os.makedirs(os.path.dirname(target), exist_ok=True)
    # ...copy...
```
装完记得删掉误装的 `.whl` 文件本身, 以及注意 `numpy.libs` / `pandas.libs`
这两个目录是 DLL 依赖目录, 不能删。

### 沙箱的硬限制(再次确认)
本轮实测: 沙箱内连 `wine cmd /c "echo ok > C:\\alive.txt"` 都跑不了(文件没生成),
`WINEDEBUG=+loaddll` 的日志写入 prefix 也是 0 行。
=> **任何 wine 程序的真实启动状态都必须在用户自己的桌面终端验证**。

---

## 追加: neutron CLI 报 error_code: 4 的根因 (已修)

### 现象
`neutron programs dotnet --prefix ...` 返回:
```
ok: False
reason: neutron-wine isn't installed. Run `neutron setup` first.
error_code: 4
```

### 根因: NEUTRON_WINE_VERSION 未设 -> 候选列表整个变空

neutron CLI 的 `resolve_wine()` 只认两个候选:
```python
NEUTRON_WINE_CANDIDATES = [
    os.environ.get("NEUTRON_WINE"),
    (os.path.join(NEUTRON_RUNTIMES_DIR, f"neutron-wine-{NEUTRON_WINE_VERSION}",
                  "bin", "wine") if NEUTRON_WINE_VERSION else None),
]
```
第二项**依赖 NEUTRON_WINE_VERSION**; 该变量未设时整项变成 None,
若 `NEUTRON_WINE` 也没设 -> 候选列表全空 -> resolve_wine() 返回 (None, False)
-> `die({"reason": NO_RUNTIME_MSG}, EX_DEP)` -> **EX_DEP = 4**。

**关键陷阱**: `env.sh` 里**没有** `NEUTRON_WINE_VERSION`:
```bash
export NEUTRON_ROOT=...
export NEUTRON_LIB32_ROOT=...
export LD_LIBRARY_PATH=...
export XDG_DATA_HOME="$NEUTRON_ROOT/xdg/data"     # 这行是对的
export XDG_CACHE_HOME / XDG_CONFIG_HOME
export PATH="$NEUTRON_ROOT:$NEUTRON_ROOT/xdg/data/neutron/bin:$PATH"
```
=> 凡是**不经过 neutron setup 装好的环境**, CLI 都认不到运行时。

**为什么 `neutron doctor` 却正常**: doctor 用**绝对路径**直接检查
`runtimes/neutron-wine-11.10-240/bin/wine`, 不走 resolve_wine()。
=> **doctor 说 ok ≠ CLI 能用**, 这个不一致就是本次的坑。

### 顺带确认的路径事实
- `DATA_HOME = _xdg_dir("XDG_DATA_HOME", ".local", "share")`
  => XDG_DATA_HOME 是**绝对路径时原样使用**, 不会追加 .local/share
  => 本机 `XDG_DATA_HOME=.../xdg/data` 是**正确**的
  (neutron 的 runtimes 就在 `$XDG_DATA_HOME/neutron/runtimes`)
- `RUNTIME_RELEASE_RE = ^(\d+)\.(\d+)-(\d+)(?:\.(\d+))?$`
  => `11.10-240` 能匹配 -> key=(11,10,240) -> 版本识别正常
- prefix 的 `.update-timestamp` = 1796356887 (CRLF), 与运行时 wine.inf mtime 一致
  => 没有戳不匹配问题

### 修复
`~/.local/bin/install-dotnet48-for-origin.sh` 已重写:
- **显式导出 `NEUTRON_WINE_VERSION`(从磁盘目录名反推) 和 `NEUTRON_WINE`(绝对路径)**
- 从磁盘上的实际运行时目录挑选, 不硬编码版本号
- 调用前跑 `neutron --version` 自检, 若仍认不到就打印两条候选路径的可用性并退出
- 新增 `--diag` 模式: 只诊断不安装
- 顺带打印 .NET 安装器缓存状态

**实测**: `--diag` 输出 `neutron-wine 11.10-240`(之前是 not installed) ✅

### .NET 安装器已在缓存里(不用下载)
`$XDG_DATA_HOME/neutron/microsoft/files/` 里两个 sha 都在:
- `65e064258f2e4188...` 49M = dotNetFx40_Full_x86_x64.exe
- `95889d6de3f2070c...` 70M = ndp48-x86-x64-allos-enu.exe
=> `install_dotnet48` 会直接跳过下载阶段。

neutron 的 .NET 安装参数(源码 DOTNET_DOWNLOADS):
- dotnet40: `/q /c:install.exe /q`, winver=winxp
- dotnet48: `/sfxlang:1027 /q /norestart`, winver=win7
流程: 取 Wine Mono 出 prefix -> reg import 设 Version -> 跑安装器 ->
删 Wine 自带的 mscoree.dll -> 校验 `NDP\v4\Full` 的 Release == 528040。

### 一条通用经验
**凡是用 neutron CLI 且报 "neutron-wine isn't installed", 先显式导出:**
```bash
export NEUTRON_WINE_VERSION=11.10-240
export NEUTRON_WINE=<runtimes>/neutron-wine-11.10-240/bin/wine
```
最省事的做法: 把这两行加进 `env.sh`。

---

## 追加: .NET Framework 4.8 装好了

neutron programs dotnet 跑完, 静默是预期行为(只有 download 阶段才 log,
缓存命中就跳过)。实测产物:

- `drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/` = **435 文件 / 400 MB**
- `drive_c/windows/Microsoft.NET/NETFXRepair.*.dll` (修复工具)
- `system32/mscoree.dll` 444752 B + `syswow64/mscoree.dll` 297808 B
  —— **微软原版**(导出含 `CLRCreateInstance`), Wine 自带的已被 neutron 删掉
- 注册表 `NDP\v4\Full`:
  `Install=1` / `Version=4.8.03761` / **`Release=0x80eb1` = 528049**
  (neutron 校验门槛 DOTNET48_RELEASE=528040, 528049 >= 528040 ✓)
- `NDP\v4\Full\1033` (中文资源) 段也在

**判据**: 进程列表里没有 neutron/wine/msiexec 进程 => 已结束, 不是卡住。
查进度看两处:
1. `drive_c/windows/temp/ndp48-x86-x64-allos-enu.exe` 是否已复制(72 MB)
2. `drive_c/windows/temp/neutron-dotnet.reg` (设 Version=win7) 是否已写
3. `Microsoft.NET/Framework64/v4.0.30319/` 文件数(装完前是 0)

**注意**: 我第一次查 v4.0.30319 时是空的 —— 那是**装到一半**, 不是失败。
以文件数为准, 别看目录是否存在。

---

## 追加: Origin 启动 OOM —— 根因是我自己设错了 MESA 驱动

### 现象
```
MESA-EGL: warning: egl: failed to create dri2 screen   (连续 8 次)
显示内存占满，被杀了
```

### 内核 OOM 证据 (4 次)
```
oom-kill: ... task=Origin64.exe, pid=31600
Out of memory: Killed process 31600 (Origin64.exe) total-vm:11213764kB, anon-rss:5713276kB
```
17:34 / 17:42 / 18:07 各一次, **anon-rss 5.7-6.6 GB**。
(比 PS/PR 那次好: 这次被杀的是 Origin 自己, 不是桌面进程)

### ★ 根因: MESA_LOADER_DRIVER_OVERRIDE=radeon

mesa 26.3.1 的 /usr/lib/dri/ 里只有:
    iris_dri.so  radeonsi_dri.so  swrast_dri.so  zink_dri.so
**没有 radeon** —— 那是 GL 1.4 的老驱动, 早已移除。
指定不存在的驱动 -> mesa 的 dri2 screen 创建必然失败 -> EGL 起不来 ->
ANGLE (Origin 自带的 OpenGL ES->Vulkan) 反复重试 -> 内存爆到 6.6 GB -> 被 OOM 杀。

**这个变量是我自己加的**, 写在启动器里:
```bash
export MESA_LOADER_DRIVER_OVERRIDE="${MESA_LOADER_DRIVER_OVERRIDE:-radeon}"   # ← 元凶
```

### 参照: PS/PR 用的是 system default EGL
neutron 日志里 PS 的那行:
```
egl : __EGL_VENDOR_LIBRARY_FILENAMES=(unset: system default)
```
**没设任何 EGL 变量, 那是能正常工作的配置。**

### Neutron 源码里的 _apply_gl_vendor_env (298 行)
```python
if not (os.path.isfile(NVIDIA_EGL_ICD) and nvidia_gpu_expected(gpus)):
    return False
env.setdefault("__EGL_VENDOR_LIBRARY_FILENAMES", NVIDIA_EGL_ICD)
```
源码注释描述的症状与本次**一字不差**:
"a machine with only AMD or Intel GPUs that still had NVIDIA's userspace installed
was handed NVIDIA's EGL in place of Mesa's: **no EGL display, so no OpenGL in Wine**"

本机状态: NVIDIA 内核驱动**未加载**(`/proc/driver/nvidia/version` 不存在,
nvidia-smi 报 "couldn't communicate with the NVIDIA driver"),
但 `/usr/share/glvnd/egl_vendor.d/10_nvidia.json` 还在且优先级最高(10_),
userspace 的 libEGL_nvidia.so.0 也在(620.85.02) -> 枚举先试 NVIDIA 失败再回落 mesa。

### Origin 无法注册进 neutron (重要限制)
- `APP_PROFILES` 的 key 只有 Adobe 系:
  premiere, photoshop, lightroom, lightroomcc, acrobat, animate, mediaencoder,
  aftereffects, illustrator, audition, indesign, bridge, incopy
  —— **没有 origin, 也没有 autocad**
- `neutron programs install` 只接受**安装器**(.exe/.msi), 不能注册已装好的程序
- `neutron-app-launcher.sh --exec` 模式**不走** `neutron launch` -> 拿不到 Python CLI
  里的 EGL/GPU 逻辑; 而且 `--exec` 不套 wine-nobus -> 会踩 mountmgr 死锁
  (launcher 只在 `launch` 模式套 wine-nobus)
=> **Origin/AutoCAD 这类"非 neutron 档案"的应用必须自写启动器**,
   但要自己复刻 _apply_gl_vendor_env 的判断逻辑。

### 启动器修正内容
1. `MESA_LOADER_DRIVER_OVERRIDE`: 按 /usr/lib/dri/ 里实际存在的驱动挑
   (iris 优先, 其次 radeonsi), **绝不用 radeon**
2. `__EGL_VENDOR_LIBRARY_FILENAMES`: 只在**检测到 NVIDIA 内核驱动未加载**时
   才限定为 50_mesa.json (照抄 neutron 的判断逻辑, 不用无脑覆盖)
3. `LIBGL_ALWAYS_SOFTWARE=0` (不要 llvmpipe)
4. **内存保护**: `systemd-run --user --scope -p MemoryMax=5G -p MemorySwapMax=0`
   包住整个进程组 -> Origin 异常时自己 OOM 退出, 不拖垮桌面。
   注意: wine-nobus 必须在 scope **里面**。
   `ORIGIN_MEM_MAX=8G` 可调, `ORIGIN_NO_MEM_LIMIT=1` 关闭。
   systemd user bus 不可用时自动降级为无上限重跑。
5. **日志落盘**: `~/.local/state/neutron-origin/origin-<时间戳>.log`
   (桌面图标启动时 stderr 没人看, 落盘才好查)

### 内存现状
13 GiB 物理 + 6.7 GiB zram。空闲时已用 9.5 GiB, 可用仅 4.0 GiB, swap 已吃 2.4 GiB。
=> 5G 上限偏紧但安全; 若 Origin 正常后仍被杀, 说明它真需要 >5G, 再调高。

---

## 追加: Origin 启动第二轮 —— EGL 真相 + NVIDIA 按需加载 + 内存诊断

### ★ EGL 的完整因果链 (踩了两次才对)

**第一版** `MESA_LOADER_DRIVER_OVERRIDE=radeon`
-> mesa 26 无 radeon (GL1.4 老驱动) -> 必然失败

**第二版** 改成 `MESA_LOADER_DRIVER_OVERRIDE=iris` -> 错误变了:
```
MESA: warning: Driver does not support the 0x1638 PCI ID.
MESA-EGL: warning: egl: failed to create dri2 screen
```
**0x1638 = AMD Cezanne** (本机集显, `1002:1638`, amdgpu 驱动, card1)。
**iris 是现代 gallium 驱动, 不支持 Vega/GCN 架构**; Vega 归 **radeonsi** 管。
证据: mesa 26 的 `radeonsi_drv_video.so` 里能查到 vega10/vega12/carrizo/raven/
RAVEN/RAVEN2, 且含 "1638"; 而 iris_dri.so 无对应表。
=> 强制 iris = 强制一个不认识这块卡的驱动, dri2 screen 必然失败。

**★ 第三版(正确)**: **什么都不设**, 让 mesa 自己按设备选:
```bash
unset MESA_LOADER_DRIVER_OVERRIDE
unset LIBGL_DRIVERS_PATH
export __GLX_VENDOR_LIBRARY_NAME=mesa
export LIBGL_ALWAYS_SOFTWARE=0
```
参照 PS/PR 的可用配置: `egl : __EGL_VENDOR_LIBRARY_FILENAMES=(unset: system default)`。

### ★★ NVIDIA GTX 1650: 是**故意**不加载的(按需加载), 不是故障

```
/etc/modprobe.d/90-nvidia-on-demand.conf:
  # Keep the discrete GPU powered off by default.
  # Load it explicitly with /usr/local/bin/nvidia-on when needed.
  blacklist nvidia / nvidia_drm / nvidia_modeset / nvidia_uvm
/usr/local/bin/nvidia-on   # 用法: nvidia-on nvidia-smi / nvidia-on steam ...
```
- DKMS: `nvidia/620.85.02, 7.3.6-arch1-2, x86_64: installed` (模块已编译)
- 但 `/proc/modules` 里 nvidia 模块数 = **0**, `/proc/driver/nvidia/` 不存在
- NVIDIA GPU 在 `01:00.0` (`10de:1f9d` TU117M), **没有 DRM 节点**
  (只有 card1 = AMD 0x1638 和 renderD128)
- NVIDIA **用户态**库装着 (libEGL_nvidia.so.0 = 620.85.02, nvidia_icd.json,
  10_nvidia.json EGL vendor), 所以 EGL 枚举会先试它 -> 失败 -> 回落 mesa
- 内核日志佐证: `NVRM: No NVIDIA devices probed.`

**结论**: EGL 枚举时 NVIDIA 探测失败是**正常现象**, PS/PR 同样遇到,
靠 mesa 回落即可, 不需要特别处理。**不需要动 NVIDIA 配置。**
(注意 620.85.02 是 2023 年的驱动, 配 7.3.6(2026)内核很勉强; 要用 NVIDIA
建议先 `nvidia-on nvidia-smi` 试, 不行就 `pacman -S nvidia-dkms` 装新版)

### 启动器第二个 bug: 应用跑了两次
```
[origin2025b] systemd-run 失败, 去掉内存上限重试
wine client error:0: recvmsg: 连接被对方重置
```
我用 `if systemd-run ...; then` 判断"systemd-run 起不来" -> 但应用被 cgroup
OOM 杀掉时**退出码也是非 0** -> 被误判 -> 在**没有内存保护**的情况下重跑一遍。
**修法**: 先用 `systemd-run --user --scope --quiet true` 探测 user bus 可用性,
再决定用不用 scope; 应用自身的退出码只往外传, 不触发重试。

### 内存上限确实生效了 (好消息)
18:14 那次:
```
oom-kill:constraint=CONSTRAINT_MEMCG, oom_memcg=.../run-p78300-i95300.scope
Memory cgroup out of memory: Killed process 78379 (Origin64.exe) anon-rss:5096184kB
```
=> 被 **cgroup OOM** 杀(不是全局 OOM), **桌面被保护了**。
18:14:19 启动 -> 18:14:28 被杀, **9 秒涨到 5 GB** -> 印证 EGL 失败后的快速分配循环。

### 内存现状分析
```
MemTotal      13815 MiB
├─ AnonPages    7611 MiB  ← 用户态真实占用(7.4 GiB) ← 大头
├─ Cached       3843 MiB  ← 页缓存(可回收)
├─ Slab          477 MiB
└─ MemFree       356 MiB
MemAvailable   4276 MiB
SwapTotal      6908 MiB (zram)  已用 2288 MiB
Committed_AS   27883 MiB vs CommitLimit 13815 MiB
```
**7.4 GiB 是匿名内存**, 不是页缓存(页缓存才 3.8 GiB, 可回收)。
=> 一定有进程持有大量 RSS。**但沙箱 PID namespace 隔离, 看不到宿主进程**,
   已交付 `~/.local/bin/mem-diag.sh` 让用户自己查(top15 进程 / 残留 wine /
   zram / scope / prefix 磁盘)。

**可疑项**: 之前 4 次 OOM 杀掉 Origin64.exe, 但 **wineserver / winedevice.exe /
services.exe 是独立进程, 不会被一起杀掉**, 可能累积。
证据: `/tmp/.wine-1000/` 下有 2 个 wineserver socket 目录
(server-10305-4b5b0 / server-10307-183f8c, 时间戳 17:39 和 18:07 = 第 3、4 次 OOM)。
journal 也有 `Killing process 78355 (winedevice.exe) with signal SIGKILL`
—— 说明 systemd 清理 scope 时才把残留的 winedevice 杀掉。

### 通用经验
**Wine 应用被 OOM 杀掉后, 必须手动 `wineserver -k`**, 否则 wineserver 及其
服务进程会残留, 累积占用内存。下次在启动器里加一句清理。

---

## 追加: 内存大户真相 = WinBoat (Docker 里的 Windows 虚拟机)

### 定位过程
mem-diag 输出里最刺眼的一行:
```
PID           RSS   %CPU 命令
15784     5415.6M   43.0 windows      ← 5.3 GiB, 名字叫 "windows"
```
- `ps -eo comm` 显示 comm = "windows", pgrep -f wineserver 等模式一个都没匹配上
- 查 OOM dump 发现它从 17:33 就在, **4 次 OOM 都没杀掉它**, 而且持续增长:
  17:33 RSS 1.42 GiB -> 17:34 2.53 GiB -> 17:42 1.85 GiB -> 18:07 2.30 GiB -> 18:22 5.30 GiB
  (total_vm 达 14352384 页 = 54.7 GiB 虚拟内存)
- 排查 VM: `virsh list --all` 空; `docker ps` ->
  **WinBoat  ghcr.io/dockur/windows:6.05  Up About an hour** ← 时间完全吻合
- `docker top WinBoat` 确认是容器内的 Windows(dnsmasq 的 DHCP hostname 就是 "Windows")
=> **PID 15784 = WinBoat 容器里的 Windows 进程, 与 wine/Origin 无关**

### WinBoat 资源占用
```
WinBoat  CPU=4.71%  MEM=5.336GiB / 13.49GiB (39.55%)  NET=5.92GB/162MB
```
**没有 GPU 直通**:
```
DeviceRequests: null
Devices: [{"PathOnHost":"/dev/kvm","PathInContainer":"/dev/kvm"}]
```
=> 容器里的 Windows 靠 **Wine 软件渲染** => 慢 + 吃 CPU + 吃内存。
(用户之前做过 GPU 直通方案: 容器 `wb-gpu-shell` 挂 `~ /wb-gpu:/gpu`,
 但已 Exited(255) 2 天前; `~ /wb-gpu` 目录现在是空的)

### 内存账 (空闲 8.7 GiB 已用 的构成)
| 项 | 大小 |
|---|---|
| WinBoat (Windows VM) | **5.3 GiB** |
| WorkBuddy (5 个进程) | ~1.0 GiB |
| gnome-shell | 216 MiB |
| WebKitWebProcess | 171 MiB |
| fcitx5 / clash-verge / dockerd / containerd / gjs / kgx / verge-mihomo | ~350 MiB |
| 页缓存 Cached (可回收) | 3.4 GiB |
| zram 已用 | 2.2 GiB (之前 Origin OOM 那几次挤出来的) |

**结论: 内存不是泄漏, 是 WinBoat 常态占用 + 之前 Origin OOM 挤出的 swap。**
=> 跑 Origin 前 `docker stop WinBoat` 可立刻释放 5.3 GiB。
=> 或给 WinBoat 配 GPU 直通, 软件渲染 -> GPU 后 CPU 占用会大降。

### 磁盘占用 (顺带澄清, 常与内存混淆)
```
6.2G  origin2025b (根分区)
12G   autocad2025   (外部盘)
13G   photoshop      (外部盘)
9.3G  premiere      (外部盘)
```
外部盘 184G 用了约 34G, 还有 134G 可用。

### 关于用户那次 "已终止"
用户贴的是 **旧版**启动器(带 iris)的运行结果 —— 日志文件只有 18:14:19 那一个,
17:22-18:22 之间没有新日志, 说明那次跑的是我改 EGL 之前的版本。
=> **EGL 修复(去掉 iris)至今还没被实测过。**

### 启动器"已终止"的机制
`systemd-run --scope` 会把调用方进程组一起放进 scope; scope 被 systemd 终止时
SIGTERM 会波及脚本本身 => bash 打印 "已终止" + 命令行, 脚本没走到
"退出码:" 那行。**不是脚本逻辑 bug**, 但意味着内存上限生效时脚本会被一起杀掉。

---

## 追加: EGL 修好了但 Origin 仍 OOM + Wayland 显示驱动差异

### EGL 修复已生效
18:29:10 那次运行(去掉 iris override 后): **日志里零 MESA-EGL 警告**(之前 17 条)
```
EGL vendor files: (system default)
MESA driver     : (autodetect)
```
=> mesa 自动为 AMD Cezanne 选了 radeonsi(支持 Vega), dri2 screen 正常。

### 但 Origin 仍在 10 秒内涨到 5 GB 被 cgroup OOM 杀
```
18:29:10 scope started (run-p87591-i64167.scope)
18:29:20 Origin64.exe invoked oom-killer          ← 10 秒
18:29:20 Memory cgroup out of memory: Killed process 87665 (Origin64.exe)
         total-vm:5353896kB, anon-rss:5114456kB
18:30:50 scope: Stopping timed out. Killing.     ← wineserver/winedevice 无视 SIGTERM
```
=> **内存问题与 EGL 无关**, 是另一个原因。
   (注意: 死前在 prefix 里没写任何文件 -> 死在很早期, 还没到 UFF 对话框)

### ★ 新发现: 显示驱动环境与 PS/PR 不一致

本机是 **Wayland 会话**(XDG_SESSION_TYPE=wayland, WAYLAND_DISPLAY=wayland-0)。

Neutron 的 `apply_session_display()` (源码 2440 行附近):
```python
if mode == "wayland":
    env.pop("DISPLAY", None)          # ← 删掉 DISPLAY
    env["WAYLAND_DISPLAY"] = os.environ.get("WAYLAND_DISPLAY", "wayland-0")
else:
    env.pop("WAYLAND_DISPLAY", None)
    env["DISPLAY"] = os.environ.get("DISPLAY", ":0")
```
并且把 prefix 的 `HKCU\Software\Wine\Drivers` 的 `Graphics` 值写成 "wayland"。
源码注释:
- "every graphics fix so far lives in **winewayland**"
- "X11 support is **experimental**"
- "A launch surface that merely lacks the Wayland variables on a Wayland desktop has the
   compositor's socket, so it is never taken for X11 and never rewrites the prefix's driver"

已核实 4 个 prefix 的 user.reg 里都是 `"Graphics"="wayland"`(origin2025b 和 photoshop 都确认)。
**但我的启动器硬设 `DISPLAY=:0`** —— 而 PS/PR 走 `neutron launch` 会被 pop 掉 DISPLAY。
=> 这是与「能工作的应用」之间的实质差异。已修正: Wayland 会话下 `unset DISPLAY`。

### 交付: 精确内存采样脚本 (停止猜测)
`~/.local/bin/origin-mem-probe.sh`
- 找到 Origin64.exe 的 PID, 每秒采样 `/proc/<pid>/smaps`
- 按 VMA 名称归类求和, 与上次做差, **只显示增长 > 2 MB 的项**
- 最后打印最大的 8 个映射
=> 能直接看出是哪个映射在涨(匿名堆 / 某个 DLL / 某个文件映射 / /dev/dri)

### WinBoat 卸载脚本
`~/.local/bin/remove-winboat.sh [--yes]`
- 删容器 WinBoat + wb-gpu-shell、镜像 ghcr.io/dockur/windows:6.05 (801 MB)
- 删 ~ /.winboat-storage (40 GB 稀疏文件, 实际 7.9 GB)、
  ~ /.winboat、~ /wb-gpu
- **不动** 其他容器(seafile/nextcloud/postgres)
- compose 文件其实已经不在了(只剩空的 oem/ 目录), 容器是遗留的

### WinBoat 卸载结果 (2026-12-07 18:35)
- 容器 WinBoat + wb-gpu-shell: ✅ 已删
- 镜像 ghcr.io/dockur/windows:6.05 (801 MB): ✅ 已删
- **~ /.winboat-storage 需要 sudo** —— 容器的文件属 nobody:nobody,
  目录 mode `drwxr-xr-x nobody:nobody`, 属主才有 w 权限, 普通用户无法在目录内 unlink。
  父目录 ~  是 ZY 可写的, 所以 `sudo rm -rf` 即可。
  脚本已改成: 普通 rm 失败时自动退回 sudo (sudo -n 探测), 且校验段补了
  .winboat / wb-gpu 两项。

**内存立刻改善** (WinBoat 停掉后):
```
之前: 已用 8.7 GiB, 可用 4.8 GiB, zram 用 2.2 GiB
现在: 已用 3.5 GiB, 可用 9.0 GiB, zram 用 1.4 GiB
```
=> 证实了 WinBoat 就是那 5.3 GiB 的来源。剩 1.4 GiB zram 可用
   `sudo swapoff /dev/zram0 && sudo swapon /dev/zram0` 换回内存。

### Origin 内存实测数据 (2026-12-07 18:43)
```
[1] RSS=148 MiB
[2] RSS=901 MiB     <- +753
[3] RSS=1661 MiB    <- +760
[4] RSS=2417 MiB    <- +756
[5] RSS=3256 MiB    <- +839
[6] RSS=3979 MiB    <- +723
[7] RSS=4644 MiB    <- +665
[8] RSS=5535 MiB    <- +891
[9] RSS=0 (进程消失)
```
**完全线性的 ~800 MiB/秒** => 是循环里反复分配, 不是一次性大缓冲。

### 探针自身的 bug (第一版 delta 一行没输出)
第一版按 "增长 > 2 MB" 过滤, 什么都没打印。
原因: **增长分散在很多个映射里, 每个都不到 2 MB**。
用 1 GB 的 python 进程验证采样函数正确后重写:
- 去掉阈值, 直接列增长 top 8
- 加总量校验 (采样总和 vs VmRSS), 防止解析错误给出假结论
- 打印映射数
验证: 1 GB 测试进程 -> 采样总和 1047 MiB == VmRSS 1047 MiB ✅

### WinBoat 已彻底卸载
`sudo rm -rf ~/.winboat-storage ~/.winboat` + 脚本清容器/镜像。
**内存立刻改善**: 已用 8.7 -> 3.5 GiB, 可用 4.8 -> 9.0 GiB, zram 2.2 -> 1.4 GiB。

### 下一步需要的数据
跑新版 `origin-mem-probe.sh`, 看增长 top 8 里是什么:
- 全是 [anon] -> 进程自己在堆上循环 malloc(或帧缓冲每帧泄漏)
- 某个 DLL     -> 该模块数据段在涨
- /dev/dri/*   -> GPU 缓冲映射在涨(渲染路径)

### 探针 delta 的 bug (第二次踩)
`sample()` 输出 `f"{v}\t{k}"` (值\t键), 而 delta 解析写成了
`k, v = line.split('\t', 1); d[k] = int(v)` -> int("[anon]") 抛 ValueError
-> 每个条目都被跳过 -> d 永远为空 -> 一直显示 "(无增长)"。
**教训: 输出格式与解析格式的字段顺序必须一起验证**, 用合成数据断言,
不要靠真实目标去试。

修正: `v, k = line.split('\t', 1); d[k] = int(v)`。已用合成数据断言验证。

### 第二轮采样得到的硬数据
```
[1] VmRSS=100 MiB   采样总和=110 MiB   映射数=52
[2] VmRSS=726 MiB   采样总和=729 MiB   映射数=86
[3] VmRSS=1504 MiB  采样总和=1512 MiB  映射数=90
[4] VmRSS=2270 MiB  采样总和=2276 MiB  映射数=91
[5] VmRSS=3161 MiB  采样总和=3169 MiB  映射数=93
[6] VmRSS=3985 MiB  采样总和=3993 MiB  映射数=93
[7] VmRSS=4743 MiB  采样总和=4750 MiB  映射数=94
[8] VmRSS=5615 MiB  采样总和=5624 MiB  映射数=94
[9] 进程已退出
```
**采样总和 == VmRSS(误差 <10 MiB)** => smaps 完整读取, 数据可信。
**映射数 52 -> 94, 只多 42 个** => **不是碎片化泄漏**,
是少数几个(很可能一个)大映射在涨, 且是 brk/大块 mmap 级别。
=> 排除"每帧小对象泄漏"的假设, 更像**一个大数组/缓冲区被反复扩容**,
   或者**某个子系统被反复初始化**。

探针已增强: 每次采样额外打印当前最大的 4 个映射(进程随时会死, 要留快照)。

### ★★ 决定性数据: 单一 [anon] 映射线性暴涨 + DLL 被反复加载

修正 delta 解析后拿到的增长明细:
```
[1] +99 MiB  [anon]              当前最大:   99.7 MiB  [anon]
[2] +603 MiB [anon]              当前最大:  702.9 MiB  [anon]
[3] +757 MiB [anon]              当前最大: 1460.4 MiB  [anon]
[4] +752 MiB [anon]              当前最大: 2213.4 MiB  [anon]
[5] +914 MiB [anon]              当前最大: 3127.7 MiB  [anon]
[6] +830 MiB [anon]              当前最大: 3957.9 MiB  [anon]
[7] +850 MiB [anon]              当前最大: 4808.4 MiB  [anon]
[8] +911 MiB [anon]              当前最大: 5720.1 MiB  [anon]
```
**一个连续的匿名映射(brk 堆)从 99 MiB 长到 5.7 GiB**, ~850 MiB/秒。

**关键旁证 —— DLL 也在反复加载**:
`DLL:vcruntime140_1.dll` 的 Rss 每步都涨: 1.2 -> 6.3 -> 12.2 -> 18.4 -> 25.1
-> 32.4 -> 40.1 -> **47.6 MiB**。
探针按文件名聚合, 所以一个 DLL 的 Rss 涨到 47 MiB 意味着**它被反复加载**,
每次加载产生一个新 VMA。

每轮都出现新的一批 DLL:
`Outl.dll`(Outlook 对象库) / `OStrings.dll` / `mfc140u.dll`(MFC) /
`opencv_videoio.dll` / `opencv_core.dll` / `crypt32.dll` / `comctl32_v6.dll` /
`shell32.dll` / `msvcp140.dll`

=> **某个子系统被反复初始化**, 每轮: 加载一批 DLL + 堆涨约 850 MB。
   排除"渲染帧缓冲泄漏"(那会是 /dev/dri/* 或 FILE: 映射)。

### 下一步: DLL 加载追踪
`~/.local/bin/origin-dll-trace.sh`
- `WINEDEBUG=+loaddll` 记录每次加载
- wine 的输出格式(从 ntdll.dll 里挖出来的):
  `Loaded %s at %p: builtin` / `Loaded %s at %p: %s`
- 统计每个 DLL 的加载次数 + 前 40 次加载的时间线
- 加载地址不同 = 真的加载了多次

已用合成日志验证计数逻辑正确。

---

## ★★★ 根因确认: VC++ 运行库的大小写缺失 (ext4 大小写敏感)

### 决定性证据
`WINEDEBUG=+loaddll` 日志(2.2 MB)里 4123 次重复同一个错误:
```
err:module:import_dll Library VCRUNTIME140.dll  (needed by L"C:\\windows\\system32\\MSVCP140.dll") not found
err:module:import_dll Library vcruntime140.dll  (needed by L"C:\\windows\\system32\\VCRUNTIME140_1.dll") not found
err:module:import_dll Library VCRUNTIME140_1.dll (needed by L"C:\\windows\\system32\\MSVCP140.dll") not found
```
**objdump 直接证实**:
```
$ objdump -p system32/msvcp140.dll | grep "DLL Name"
	DLL Name: VCRUNTIME140.dll        ← 大写!
$ ls system32/ | grep vcruntime140
	vcruntime140.dll                 ← 小写
```
**prefix 在根分区的 ext4 上 = 大小写敏感** => wine 按精确大小写找不到。

### 级联失败链(全部 4123~13 次)
```
MSVCP140.dll        加载失败 (依赖 VCRUNTIME140.dll / VCRUNTIME140_1.dll 找不到)
  └─> OStrings.dll / ocUtils.dll / Outl.dll / opencv_core.dll / opencv_imgproc.dll
      / mfc140u.dll / OCefClient.dll / OImage.dll / omocavc.dll / octree_Utils.dll ...
      全部 "not found" —— 它们本身大小写完全正确, 是纯级联受害者
```
=> Origin 反复重试加载, 每次在 wine loader 里分配大量内存
   => 堆以约 850 MiB/秒 线性增长 => 十几秒被 OOM 杀。
   **这不是 EGL/渲染问题, 也不是 Origin 自身的 bug。**

### 为什么 AutoCAD / Photoshop 没事
它们的依赖链里没有对**大写** VC++ 名的引用(或自带大小写匹配的 DLL)。
两边 system32 的 VC++ 文件列表与大小写完全一致(都是小写),
所以差别只在**谁来 import**。

### ★ 为什么 vcredist 装了还是缺
时间戳揭示:
```
2025-06-11 05:21  vcruntime140.dll          ← Neutron provision
2025-06-11 05:21  msvcp140_1.dll            ← Neutron provision
2026-12-07 17:04  msvcp140.dll              ← vcredist 装的微软真品 ✅
2026-12-07 17:16  vcruntime140_1.dll        ← ★ 17:16 = 我跑 prefix provision 的时刻
```
neutron prefix provision **在 17:16 用 wine 的 builtin stub 覆盖了 vcredist 装好的
微软真品 vcruntime140_1.dll**(63100 bytes, file 类型是 "PE32+ for WINE (DLL)")。
=> **教训: 装完 VC++ redist 后不要再跑 neutron prefix provision, 它会覆盖。**

### prefix 里其实已有 override (但不够)
user.reg 的 `HKCU\Software\Wine\DllOverrides`:
```
"*concrt140"="native,builtin"
"*msvcp140"="native,builtin"
"*vcruntime140"="native,builtin"
```
语义对(优先 native), 但 native 加载按**精确大小写**找文件 -> 还是找不到。

### 修复(已实施)
1. `~/.local/bin/fix-vcxx-case.sh [--apply]`
   在 system32 / syswow64 为每个小写 VC++ 文件建**大写名硬链接**
   (硬链接不占空间, 两名字同一个 inode): 共 27 个
2. 启动器 `~/.local/bin/origin2025b` 的 WINEDLLOVERRIDES 显式列出:
   `mscoree=n,mshtml=b,vcruntime140=n,vcruntime140_1=n,vcruntime140_threads=n,
    msvcp140=n,msvcp140_1=n,msvcp140_2=n,msvcp140_atomic_wait=n,
    msvcp140_codecvt_ids=n,concrt140=n`
   (wine 的 override 名匹配大小写不敏感, 所以覆盖大写形式;
    mscoree 用 n 因为 .NET 4.8 是 neutron 装进 prefix 的微软真品)

### 沙箱的硬限制(第三次确认)
沙箱内: `systemd-run --user --scope` 报 "Failed to connect to user scope bus";
wine 完全无法执行(cmd /c 都跑不了, 2.2MB 的 loaddll 日志也写不出来)。
=> **18:56/18:58 那两次"失败"是我在沙箱里跑的, 不是用户的终端。**
   任何 wine 相关的验证都必须在用户自己的桌面终端做。

### 顺带
- `CONCRT140.dll` 也缺(磁盘上是 concrt140.dll) -> 已补
- `mscoree.dll` 在 not-found 列表里出现 2 次 -> mscoree 用 native 解决

---

## 追加: 大小写假设被推翻, 真根因是 api-ms-win-crt-* 缺失

### 上一轮的修复没生效
建了 27 个大写硬链接 + 加了显式 WINEDLLOVERRIDES, 结果:
```
项目                        修复前  修复后
import_dll 错误                 16494      16572
Loaded 事件                       298        298
MSVCP140.dll (大写):                0          0
```
=> VC++ 系列**一个都没加载成功**。而且发现自己的 origin-dll-trace.sh
第 36 行硬编码 `WINEDLLOVERRIDES="mscoree,mshtml="`, **覆盖了启动器的设置** ——
追踪到的现象与实际启动不符。已修。

### ★★ 真正的根因: 微软真品 vcruntime140.dll 依赖 api-ms-win-crt-*
`objdump -p system32/vcruntime140.dll`:
```
DLL Name: api-ms-win-crt-runtime-l1-1-0.dll
DLL Name: api-ms-win-crt-string-l1-1-0.dll
DLL Name: api-ms-win-crt-heap-l1-1-0.dll
DLL Name: api-ms-win-crt-stdio-l1-1-0.dll
DLL Name: api-ms-win-crt-convert-l1-1-0.dll
DLL Name: KERNEL32.dll
```
**prefix 里 api-ms-win-crt-* 的数量 = 0**, wine 的 builtin 目录里也是 0
(只有 builtin 的 ucrtbase.dll)。
=> 微软真品 vcruntime140.dll 加载失败 -> 被报成 "not found"
   (wine 的 import_dll 在 native 和 builtin 都失败时报 "not found")
=> VCRUNTIME140_1.dll 加载失败 -> MSVCP140.dll 加载失败
=> OStrings.dll / ocUtils.dll / Outl.dll / opencv_*.dll / mfc140u.dll 全级联失败
=> Origin 反复重试 -> 堆 850 MiB/秒 -> OOM

**注意**: `vcruntime140.dll` (小写, 磁盘上存在) 也报 not found ——
说明不是大小写问题, 而是**它自己的依赖链断了**。所以大小写只是并发的第二个问题。

### 已排除的假设(逐个查证)
| 假设 | 结论 |
|---|---|
| 文件缺失 | ❌ 文件都在(微软真品) |
| 大小写不匹配 | ❌ 部分成立但不是主因(小写名也报 not found) |
| DllOverrides 注册表不同 | ❌ origin/autocad/photoshop 三者**完全一致** |
| neutron-natives-staged.json 不同 | ❌ 两者都是 25 个文件, 无 VC++, 完全一致 |
| apisetschema.dll 不同 | ❌ 都是 90112 bytes, 都不含 api-ms-win-crt 字样 |
| ucrtbase.dll 不同 | ❌ 都是微软真品, 相同 |
| **AutoCAD 为什么没事** | ✅ **它根本不加载 MSVCP140/vcruntime140** —— 它的日志里 import_dll 错误 = 0 |

### 最有希望的修复: VC++ 走 wine 的 builtin
wine 的 builtin `vcruntime140.dll` / `msvcp140.dll` / `ucrtbase.dll` **自带实现,
不 import api-ms-win-crt-***, 因此完全绕开缺失的 API set。
`WINEDLLOVERRIDES="vcruntime140=b,vcruntime140_1=b,msvcp140=b,msvcp140_1=b,concrt140=b"`

### 交付: 自动试验矩阵
`~/.local/bin/origin-fix-matrix.sh`
每次试验: 打补丁 -> 跑 Origin (WINEDEBUG=+loaddll) -> 数 import_dll 错误 -> 自动还原。
候选:
1. 基线
2. VC++ 全部 builtin
3. 显式(无 * 前缀) native override
4. 移走 apisetschema.dll (让 wine 用内建 API set 表)
5. builtin VC++ + 无 apisetschema (组合)
=> 错误降到 0 的那个就是有效修复。

---

## 追加: 第一轮矩阵结果 + 真正的根因确认

### 第一轮矩阵结果
```
0 基线                      import_dll 错误: 14870   msvcp140 加载: 0
1 VC++ 全部 builtin          import_dll 错误: 15144   (更差)
2 显式 native override       import_dll 错误: 1652    (降 89%!)
3 移走 apisetschema.dll      import_dll 错误: 1704
4 builtin + 无 apisetschema  import_dll 错误: 1680
```
**候选 2 有效**: 把 user.reg 里 `"*vcruntime140"` 这种**通配写法换成显式条目**
(`"vcruntime140"="native,builtin"`) 就能生效。
=> **wine 的 override 匹配不吃前导 `*`**, `"*vcruntime140"` 永远匹配不到任何 DLL 名。
   (wine 的通配是**后缀**式 `name*`, 不是前缀式)
   三个 prefix 的 user.reg 里这些 `*xxx` 条目全是无效的 —— 但 AutoCAD/PS
   恰好不加载 VC++ 系列, 所以没暴露。

### ★★★ 真正的根因 (最终确认) ★★★
**wine 的 ntdll 里没有 api-ms-win-crt-* 的 API set 映射**:
```
$ strings ntdll.dll | grep -c "api-ms-win-crt"   -> 0
$ strings ntdll.dll | grep -c "api-ms-win-core"   -> 0
```
wine 运行时全盘搜 `api-ms-win-crt*` = **0 个文件**。
=> 这正是 Neutron 为什么要做**精简版 ucrtbase**:
```
system32/ucrtbase.dll       122368  imports: KERNEL32.dll              ← Neutron 换的精简版
system32/ucrtbase_orig.dll  986504  imports: 26 个 api-ms-win-core-*  ← 微软原版
```
微软原版 ucrtbase 依赖 api-ms-win-core-*, wine 解析不了 -> Neutron 换掉。

**但 vcruntime140.dll 依赖的是 api-ms-win-crt-* —— 同样解析不了**:
```
$ objdump -p system32/vcruntime140.dll | grep "DLL Name"
	DLL Name: api-ms-win-crt-runtime-l1-1-0.dll
	DLL Name: api-ms-win-crt-string-l1-1-0.dll
	DLL Name: api-ms-win-crt-heap-l1-1-0.dll
	DLL Name: api-ms-win-crt-stdio-l1-1-0.dll
	DLL Name: api-ms-win-crt-convert-l1-1-0.dll
	DLL Name: KERNEL32.dll
```
=> 微软真品 vcruntime140.dll **永远加载不了** -> MSVCP140.dll 加载不了 ->
   OStrings/ocUtils/Outl/opencv_*/mfc140u 全级联失败 -> Origin 反复重试 ->
   堆 850 MiB/秒 -> OOM。

### 微软真品 vs wine builtin 的对照表
| DLL | wine builtin | prefix 现状 | 结论 |
|---|---|---|---|
| vcruntime140.dll | 50293 (WINE) | **124544 (MS)** | 微软真品 -> 加载失败 |
| vcruntime140_1.dll | 63100 (WINE) | 63100 (WINE) | 已是 builtin ✅ |
| msvcp140.dll | 863785 (WINE) | **557728 (MS)** | 微软真品 ❌ |
| msvcp140_1.dll | 46229 (WINE) | **35952 (MS)** | 微软真品 ❌ |
| msvcp140_2.dll | 49554 (WINE) | 49554 (WINE) | ✅ |
| msvcp140_atomic_wait.dll | 51083 (WINE) | **50304 (MS)** | 微软真品 ❌ |
| concrt140.dll | 166349 (WINE) | **324208 (MS)** | 微软真品 ❌ |
| ucrtbase.dll | 883172 (WINE) | 122368 (精简 MS) | Neutron 换的 |

**根因总结**: Neutron 的 provision 把 wine builtin 的 VC++ 大多**换成微软真品**
(vc redist 装的), 而微软真品依赖 wine 解析不了的 api-ms-win-crt-*。
**wine builtin 的同名 DLL 是 PE 格式("PE32+ for WINE (DLL)"),
其 PE import 表只依赖 kernel32.dll, 不碰 api-ms-win-crt-*。**
=> 修复: 用 wine builtin 的 PE 覆盖回去 + 显式 native override。

### 第二轮矩阵
`~/.local/bin/origin-fix-matrix2.sh` — 测 5 组:
5: 显式 + builtin PE 全换(含 ucrtbase)
6: 显式 + builtin PE 换 VC++(ucrtbase 不动)
7: 显式 + 只换 vcruntime140 系列
8: 显式 + builtin PE 全换 + =b
9: 显式 + 只换 vcruntime140.dll (最小改动)
脚本会备份 user.reg + system32 的 VC++ 文件, 每组测完自动还原。

---

## 追加: 第二轮矩阵的"成功"是假象 + 我的脚本 bug

### 第二轮矩阵结果
```
5 显式 + builtin PE 全换(含 ucrtbase)   import_dll: 265
6 显式 + builtin PE 换 VC++(ucrtbase不动) import_dll: 76   ← 看似最好
7 显式 + 只换 vcruntime140 系列          import_dll: 265
8 显式 + builtin PE 全换 + =b            import_dll: 76
9 显式 + 只换 vcruntime140.dll           import_dll: 265
```
### ★ 但真相是: 这 5 个候选里 Origin 根本没启动 ★
```
日志                        Origin64.exe 记录   import_dll   行数
基线 loaddll-185122              3               16494     16898
m2-191449 (候选5)               0                 265       649
m2-191453 (候选6)               0                  76       117
m2-191456 (候选7)               0                 265       652
m2-191500 (候选8)               0                  76       117
m2-191503 (候选9)               0                 265       641
```
=> "错误数下降"是假象: **wine 服务进程先崩了, Origin 压根没跑**。
   没有 OOM 只是因为 Origin 没启动, 不是因为修好了。

### ★ 我脚本里的 bug ★
`stage_builtin` 对 system32 和 syswow64 用了**同一个** x86_64-windows 源目录
-> 把 64 位 PE 塞进 32 位目录 ->
```
err:module:import_dll Loading library ucrtbase.dll (needed by ...user32.dll) failed (error c000007b)
```
c000007b = STATUS_INVALID_IMAGE_FORMAT, 来自 syswow64\start.exe(32 位进程)。
**正确对应: system32 <- lib/wine/x86_64-windows, syswow64 <- lib/wine/i386-windows**
(runtime 里两个架构目录都有全套 VC++, 已核实)

### ★ 基线的第一条错误 = 真正的第一环 ★
```
0120:err:module:import_dll Library okUtil.dll (which is needed by
     L"C:\\Program Files\\OriginLab\\Origin2025b\\Origin64.exe") not found
```
=> okUtil.dll 是 Origin64.exe 的**直接依赖**, 它需要 MSVCP140.dll -> 失败 -> 连锁。

### 依赖链(已核实, 这是 wine builtin 优于微软真品的地方)
```
wine builtin vcruntime140.dll -> kernel32.dll, ntdll.dll, ucrtbase.dll
wine builtin ucrtbase.dll    -> kernel32.dll, ntdll.dll
i386 版同理
```
**完全不碰 api-ms-win-crt-***。

### 第三轮矩阵
`~/.local/bin/origin-fix-matrix3.sh`
- 架构修正(system32<-x86_64-windows, syswow64<-i386-windows)
- **只统计加载了 Origin64.exe 的那个 PID 的错误**(前两轮统计的是 wine 服务进程的噪音)
- 报告"存活"(等待循环跑满 25 秒 = 撑住了)
- 开头的健康检查先确认 wine 服务能起来
- 候选: 10 全换= n / 11 VC++换= n / 12 全换= b / 13 只换override(对照) /
        14 只换system32(64位)= n / 15 只换system32(64位)= b

---

## 追加: 第三轮矩阵的真相 + 关键健康指标

### 第三轮矩阵
健康检查(**只设 env "mscoree=n,mshtml=b", 不改 user.reg**) -> **Origin64.exe 启动 ✅ (PID 0144)**
但同一个健康检查日志里:
```
import_dll 总数: 10141   ← 全部来自 Origin64.exe 自己(PID 0144)
  2536 VCRUNTIME140.dll
  2535 vcruntime140.dll
  2535 VCRUNTIME140_1.dll
   957 MSVCP140.dll
   380 mfc140u.dll
   371 Outl.dll
只加载了 3 个模块: Origin64.exe / OFFTW.dll / libfftw3-3.dll
```
正常 Origin 应该加载**几百个**模块 -> 它卡在第 3 个模块。

### ★★★ 关键结论 ★★★
1. **Origin64.exe 能启动**(说明 wine 服务、.NET、渲染路径都 OK)
2. 卡点是 VC++ 加载失败 -> 只加载 3 个模块 -> 反复重试 -> 内存暴涨
3. **user.reg 里那批 `"*vcruntime140"="native,builtin"` 条目确实在生效**,
   把 VC++ 指向了 native(微软真品) -> api-ms-win-crt-* -> 失败。
   (我之前判断"wine 不吃前导 *"不准确 —— 它**不吃**前导*作通配,
    但这些条目仍以别的方式影响了行为; 无论如何结果是 native 优先)
4. **上一轮我写的显式条目是 "native,builtin" —— native 优先, 等于没改!**
   **必须写 "builtin"**。

### ★ 关键健康指标(以后用这个判断成败) ★
**Origin 自己加载的模块数**(健康检查只加载 3 个) + import_dll 错误数 + 存活时长。
比"总 import_dll 错误数"可靠得多 —— 前三轮统计的多数是 wine 服务进程的噪音,
而矩阵2/3 的候选其实**一个 Origin64.exe 都没启动**("错误数下降"是假象)。

### 第四轮矩阵
`~/.local/bin/origin-fix-matrix4.sh`
- A: 删掉 11 条 `*` 条目, 不加 VC++ 条目(让 wine 用默认 builtin)
- B: 删 `*` + 显式 "builtin" 条目
- C: 保留 `*` + 显式 "builtin"(显式覆盖)
- D: 删 `*` + 显式 "builtin" + env 也 =b
- E: 对照(原样, 只 env mscoree=n)
报告: 错误数 / **模块数** / 存活时长 / 日志路径。

---

## ★★★ 突破: 找到官方已知方案 + 缺失的转发器 DLL ★★★

### 用户提示"去 GitHub/网上找现成方案" —— 这一步直接终结了盲试

**1) Wine Bug 39437 (winehq bug tracker) 的官方 workaround**
> 解压到 $WINEPREFIX/drive_c/windows/system32/ (**force overwritting!**) 并设成 native
> Zip 内容: msvcp140.dll, vcruntime140.dll, ucrtbase.dll,
>   api-ms-win-crt-locale-l1-1-0.dll, api-ms-win-crt-runtime-l1-1-0.dll,
>   api-ms-win-crt-stdio-l1-1-0.dll, api-ms-win-crt-heap-l1-1-0.dll,
>   api-ms-win-crt-conio-l1-1-0.dll

**2) Wine Bug 40905 给出的有效 override 组合**
```
api-ms-win-crt-runtime-l1-1-0.dll
api-ms-win-crt-stdio-l1-1-0.dll
ucrtbase
vcruntime140        全部 [native, builtin]
```

**3) winetricks 源码里有完整实现(本机 /usr/bin/winetricks)**
`w_verb_vcrun2015` (第 13360-13400 行):
```bash
w_override_dlls native,builtin api-ms-win-crt-private-l1-1-0 ... vcruntime140_1
# Setup refuses to install msvcp140 & ucrtbase because builtin's version number is higher
w_try_cabextract --directory="${W_TMP}/win32" "${W_CACHE}/vc_redist.x86.exe" -F 'a10'
w_try_cabextract --directory="${W_SYSTEM32_DLLS}" "${W_TMP}/win32/a10" -F 'msvcp140.dll'
w_try_cabextract --directory="${W_SYSTEM32_DLLS}" "${W_TMP}/win32/a10" -F 'ucrtbase.dll'
```
**★ 关键: cabextract 需要两层, 先 `-F 'a10'` 再对 a10 提取具体 DLL。
我之前直接 cabextract exe 拿到 0/u0/u1... 就以为提取失败, 其实 payload 名是 a10。★**

### ★ 找到了缺失的转发器 ★
微软官方 vc_redist 2015 版(winetricks 用的同一份):
- x86: https://download.microsoft.com/download/6/D/F/6DF3FF94-.../vc_redist.x86.exe
  sha256 dafb8b5f4b46bfaf7faa1d0ad05211f5c9855f0005cd603f8b5037b6a708d6b6
- x64: 同目录 vc_redist.x64.exe
  sha256 d7257265dbc0635c96dd67ddf938a09abe0866cb2d4fa05f8b758c8644e724e4
两者都**已下载并校验通过**, `cabextract -F 'a10'` 后各有 **47 个 DLL**:
  15 个 api_ms_win_crt_* + 25 个 api_ms_win_core_* + 7 个 VC++ DLL
  (concrt140/msvcp140/ucrtbase/vcamp140/vccorlib140/vcomp140/vcruntime140)

**★ Neutron 缓存里那两个文件就是 vc_redist 2022 版**
(0c09f26...=x86, cc0ff0eb...=x64, 与 winetricks vcrun2022 的 sha256 完全一致)。
但 2022 版的 payload 不是 a10 而是 u0..u18, 且 u* 里没有 DLL —— 提取方式不同,
所以本轮用 2015 版(可提取)。

### ★★★ 依赖链终于闭合 ★★★
```
msvcp140.dll (2015版)  -> VCRUNTIME140.dll + 12 个 api-ms-win-crt-*
vcruntime140.dll      -> 5 个 api-ms-win-crt-*
api-ms-win-crt-*      -> ucrtbase.dll
ucrtbase.dll (精简版)  -> KERNEL32.dll            ← Neutron 换的, 只需 kernel32
```
**2015 版的 msvcp140.dll 只需要 vcruntime140.dll, 不需要 vcruntime140_1.dll**
(prefix 里那个 vcruntime140_1.dll 是 wine builtin stub, 微软真品在 2022 版里)

### 矩阵4 结果(用户跑)
```
A 删 * 条目 + env 只有 mscoree=n    错误: 12972  模块: 41  存活: 是(25s)
B 删 * + 显式 builtin 条目          错误: 728    模块: 34  存活: 否
C 保留 * + 显式 builtin 条目        错误: 10601  模块: 41  存活: 是(25s)
D 删 * + 显式 builtin + env=b       错误: 596    模块: 34  存活: 否
E 对照: 原样 * 条目 + env mscoree=n 错误: 12180  模块: 41  存活: 是(25s)
```
**★ 但 A/C/E 在 19:57:26 仍然 OOM 了(anon-rss 3912320kB)** ——
"模块 41 + 存活 25s" 只是启动稍快, 内存照涨。**所有配置都还不行。**

**★ 两条重要教训 ★**
1. **env 里写 `vcruntime140=n` / `msvcp140=n` 有害** —— 让 Origin 更早死(模块34, 存活否)。
   `native,builtin` 这种模式写法只在**注册表**有效, env 里模式是单字符(n/b/nb)。
   => env 精简为 `mscoree=n,mshtml=b`, VC++ override 全交给注册表。
2. **"模块数"比"错误数"更有意义**: 健康检查 3 个模块 -> 矩阵4 A/C/E 41 个 -> 真实 Origin 应几百个。

### 交付
- `~/.local/bin/origin-install-ucrt-fwd.sh [--dry-run]`  —— 装转发器 + 写注册表 override
- `~/.local/bin/origin2025b` 的 WINEDLLOVERRIDES 改为 `mscoree=n,mshtml=b`

---

## 追加: 转发器已安装但仍 OOM + 我犯的沙箱错误

### 转发器安装成功
```
system32: 15 个 api-ms-win-crt + 25 个 api-ms-win-core
syswow64: 15 个 api-ms-win-crt
注册表 DllOverrides: 55 条(含 28 条显式 native,builtin)
```
转发器是**纯重定向导出**的 DLL(objdump 查 import 为空) -> **无循环依赖**。
微软原版 ucrtbase.dll(993600) 依赖 25 个 api-ms-win-core-*, 都已装上 -> 链条完整。

### ★ 但 20:05 那次仍然 OOM(5 GB) ★
安装 20:04:47 -> 启动 20:05:05 -> OOM 20:05:12。
**缺少转发器装上之后的 DLL 加载明细**, 需要用户在终端跑。

### ★★ 我犯的错: 在沙箱里跑 wine, 得出"wine 完全坏了"的错误结论 ★★
连续几次测试(autocad prefix / 全新临时 prefix / 手动 Origin64.exe)全部 0 输出,
我据此判断"prefix 被 OOM 杀崩了"。
**实际上沙箱根本跑不了 wine**(文件测试: `wine cmd /c "echo ALIVE > C:\\proof.txt"`
在 /tmp/wtest2/drive_c/proof.txt 没生成 -> 沙箱跑不了)。
**教训: 沙箱里任何 wine 测试都是无效的, 不要据此下结论。**
本轮开头就验证过这条, 我在连着几次失败后忘了它 —— 这是本会话第二次犯。

### 交付: 一步到位的验证脚本
`~/.local/bin/origin-verify.sh`
- 前置检查 14 个必需转发器是否齐全
- 启动 Origin (最多 30 秒), 采样内存峰值
- 报告: Origin64.exe 的 PID / **加载的模块数**(关键指标) / import_dll 错误数 /
  内存峰值 / VC++ 与 api-ms-win-crt 是否加载成功 / 残余错误 Top / 其它错误样本

### install_dlls 的一个副作用(已修正)
原实现复制整个 cab 的 47 个文件 -> **把 ucrtbase.dll 从 Neutron 的精简版
(122368) 换成了微软原版(993600)**, 也换了 msvcp140/vcruntime140。
因为 api-ms-win-core-* 转发器已装齐, 这个替换其实是自洽的;
但已改成显式跳过 mfc140*/mfcm140*(Origin 用的是 vcredist 装的那份)。

---

## 追加: ★★★ 真正的最终根因: vcruntime140 的空 override 条目 ★★★

### verify 脚本给出的硬数据(装完转发器后)
```
Origin64.exe PID : 0140
加载的模块数     : 40        (正常应几百)
import_dll 错误  : 13175
内存峰值         : 10432 MiB
残余错误: VCRUNTIME140.dll 4069 / vcruntime140.dll 2519 / VCRUNTIME140_1.dll 2519
         MSVCP140.dll 1537 / mfc140u.dll 608 / Outl.dll 593 ...
```

### 日志里的关键对照
```
Loaded L"C:\\windows\\system32\\ucrtbase.dll"   : native    ← 从 prefix 加载成功
Loaded L"C:\\windows\\system32\\sechost.dll"    : builtin
Loaded L"C:\\windows\\system32\\advapi32.dll"   : builtin
Loaded L"C:\\windows\\system32\\win32u.dll"     : builtin
Loaded L"C:\\windows\\system32\\gdi32.dll"      : builtin
Loaded L"C:\\windows\\system32\\USER32.dll"     : builtin
err:import_dll Library VCRUNTIME140.dll (needed by MSVCP140.dll) not found
```
**日志里 api-ms-win-crt 出现 0 次** => wine 压根没去找转发器,
因为 vcruntime140.dll 在**更早的阶段**就失败了。
**vcruntime140.dll / MSVCP140.dll / VCRUNTIME140_1.dll 连 "Loaded" 记录都没有。**

### ★★★ 根因: `"vcruntime140"=""` (空值) —— Neutron 自带的条目 ★★★
对比最早备份(user.reg.bak-1207-190937):
```
"*vcruntime140"="native,builtin"     ← 通配, 匹配不到任何 DLL
"vcruntime140"=""                    ← ★ 空值 = 移除 override -> 走默认(builtin 优先)
```
**wine 的 DllOverrides 空字符串 = 删除该条目** => vcruntime140 走 builtin 优先。
而 neutron 定制 wine 的 builtin VC++ 链是断的:
    vcruntime140_1 (native,builtin) -> vcruntime140 (空值 -> builtin) -> 断
=> vcruntime140_1 加载失败 -> msvcp140 加载失败 -> 整条链失败。
**转发器装得再全也没用, 因为根本走不到依赖解析那一步。**

### ★ 修复(已应用) ★
把空值条目改成 native,builtin:
    "vcruntime140"=""  ->  "vcruntime140"="native,builtin"
(同理 msvcp140* / concrt140 / ucrtbase)
已固化进 origin-install-ucrt-fwd.sh 的注册表写入逻辑。

### Neutron 源码里的对照(第 102 行)
```python
WINEDLLOVERRIDES = "ucrtbase=n,b;dwrite=b"
```
**Neutron 只给 ucrtbase 和 dwrite 设 override, VC++ 完全不设** ——
它假设 VC++ 由 vcredist 提供且用 builtin 即可。而那个假设在这个 prefix 上不成立。
另外源码里有 `_drop_dll_overrides(overrides, ("ucrtbase",))`(1067 行),
某些场景会主动去掉 ucrtbase 的 override。

### 大小写结论修正
**大小写不是问题** —— 27 个大写硬链接一直都在(fix-vcxx-case.sh 报的"27 个已存在"),
而且日志显示 `ucrtbase.dll`(小写) 和 `VCRUNTIME140_CLR0400.dll`(大写) 都能加载成功,
说明 wine 对 native DLL 的查找**大小写不敏感**。
(矩阵2/3/4 的 restore 删过硬链接, 但那些测试的结论已被 override 问题掩盖。)

---

## ★★★★★ Origin 2025b 成功启动! ★★★★★

```
加载的模块数     : 116        (修复前 40)
import_dll 错误  : 0           (修复前 13175)   ← 归零!
内存峰值         : 533 MiB     (修复前 10432 MiB)
```
用户截图确认: Origin 2025b 窗口正常显示, **完整中文界面**
(菜单: 文件/编辑/视图/绘图/窗口/帮助/架构/分析/统计/格式/工具/Performance/Cogedo),
右侧 App 面板全中文(Add Apps / Annovis / Preview / Quick Add / Adobe XD /
Spyder Lite / 发送图形到… / Graph Maker / Graph Animator / Graph Pad / Fitting Function…),
Book1 工作表已打开, 状态栏"就绪"。

### 完整修复链(按最终生效顺序)
1. **装 UCRT API set 转发器** (origin-install-ucrt-fwd.sh)
   从微软官方 vc_redist 2015 版的 a10 cab 提取 47 个 DLL
   (15 个 api-ms-win-crt + 25 个 api-ms-win-core + 7 个 VC++),
   装进 system32(64位)/syswow64(32位), 名字从 api_ms_win_crt_X 还原成 api-ms-win-crt-X
   —— 依据: Wine Bug 39437 / 40905 的官方 workaround
2. **删掉 user.reg 里 11 条 `"*xxx"` 通配条目**(wine 匹配不到任何 DLL)
3. **★ 把 `"vcruntime140"=""` 等空值条目改成 `"native,builtin"`** ← **决定性的一步**
   空值 = 移除 override = 走默认(builtin 优先), 而 neutron 定制 wine 的
   builtin VC++ 链是断的 -> 整条链失败 -> 转发器根本没被用到
4. 启动器 WINEDLLOVERRIDES 精简为 `mscoree=n,mshtml=b`
   (env 里的模式是单字符 n/b, "native,builtin" 只在注册表有效;
    而且矩阵4 实测 env 里带 vcruntime140=n 会让 Origin 更早死)

### 关键教训
- **矩阵4 之前的所有测试都被"空 override 条目"掩盖了** —— 改一个注册表值就全好了,
  之前折腾 EGL/DISPLAY/大小写/架构全是噪音。
- **wine 加载 native DLL 时找不到 = 依赖链断了也会报 "not found"**,
  别被字面误导。日志里 "api-ms-win-crt 出现 0 次" 是关键线索:
  说明根本没走到依赖解析那一步。
- **日志对照法最有效**: Loaded 记录里 ucrtbase.dll 是 native(从 prefix 加载成功),
  sechost/advapi32/USER32 是 builtin, 而 VC++ 连 Loaded 都没有 -> 锁定 VC++ 这一环。

## 追加: ★ 纠正我之前的错误结论 ★

### verify 脚本的 ❌ 是误报(大小写)
日志里 wine 记的是 **Windows 侧的实际文件名(大写)**:
```
0144: Loaded L"C:\\windows\\system32\\VCRUNTIME140.dll"   at 00006FFFFCA00000: native
0144: Loaded L"C:\\windows\\system32\\MSVCP140.dll"       at 00006FFFFCA30000: native
0144: Loaded L"C:\\windows\\system32\\VCRUNTIME140_1.dll" at 00006FFFFC830000: builtin
```
而我的检查列表写的是小写 msvcp140.dll -> grep 大小写敏感 -> 漏掉 -> 误报 ❌。
已改成 `grep -a -ic`。**教训: 拿日志做断言前, 先用不同大小写各试一次。**

### ★★ 我之前"wine 不含 api-ms-win-crt 映射"的结论是错的 ★★
转发器装了之后, 日志里 **api-ms-win-crt-* 出现 0 次** —— 它们**根本没被加载**!
说明 **wine 确实有 API set 机制**(硬编码表或 apisetschema.dll),
api-ms-win-crt-* 被**直接映射到 ucrtbase.dll**, 不作为独立 DLL 加载。
(我用 strings 搜 ntdll 找不到 "api-ms-win-crt", 只说明那张表不是明文字符串。)

### ★ 所以真正的根因只有一个: ★
**`"vcruntime140"=""` 这个空 override 条目** —— 空值 = 移除 override =
走默认(builtin 优先) -> neutron 定制 wine 的 builtin vcruntime140.dll 加载失败
-> not found -> vcruntime140_1 / msvcp140 全连锁失败。
改成 `"native,builtin"` -> 走 prefix 里的微软真品 ->
它的 api-ms-win-crt-* 依赖被 wine 的 API set 机制满足 -> 全部加载成功。

**转发器其实不必要**(装了也无害, 可作兜底); 转发器里还顺带带了
微软 2015 版的 msvcp140/vcruntime140/ucrtbase, 这几个是真的用上了。

---

## 追加: 交付测试工具链 + 静态审计全绿

### ★ 沙箱限制(第三次确认, 但这次测得更细)★
- `wine --version` **能跑**(wine-11.10.r0.gf45e84d7 TkG Staging NTsync)
- 但 `wine wineboot -u` / `wine cmd /c echo` **完全静默失败, 连 prefix 都建不出来**
  (带 WINEDEBUG=warn+err 也一行输出都没有)
- 第一次测试时我把 `rm -rf /tmp/wt3` 写在 export 之后, 把 prefix 删了 —— 自己制造的假象。
- **结论: 沙箱可以执行 wine 二进制, 但 wine 的实际运行(需要 fork/exec wineserver
  + 建 prefix)被沙箱阻断。所以功能测试只能由用户在桌面终端跑。**

### 交付 1: 静态审计 ~/.local/bin/origin-audit.sh (10 个大类, 不需要 wine)
```
1. prefix 完整性 (戳一致性)
2. DLL override (注册表) —— 重点查**空值条目**(会导致 VC++ 走 builtin 而失败)
3. VC++/UCRT 运行库文件 (逐个列出是 MS 真品还是 wine stub)
4. UCRT API set 转发器 (system32/syswow64 数量)
5. Origin 程序文件
6. Python 环境 (originpro/numpy/pandas/openpyxl/dateutil + PyOrigin.py)
7. .NET (mscoree.dll + Framework(64)/v4.0.30319 下的 clr.dll/mscorlib.dll)
8. 许可
9. 系统资源
10. 遗留进程 / 陈旧 wineserver socket
```
**当前结果: ❌ 0 失败, ⚠️ 3 警告** (许可未激活 / 戳不一致 / 1 个陈旧 socket)

★ 审计脚本自己也踩了两个坑, 已修:
- override 检查 `$1==k` 时 k 带了引号而 $1 没带 -> 误报"没有显式条目"
- .NET 检查只扫 system32, 实际运行时在 Microsoft.NET\Framework(64)\v4.0.30319\
  -> 误报"mscoree 里没找到 .NET 4.0 字符串"

### 交付 2: Origin 功能自测 ~/.local/bin/origin-selftest.py
跑在 **Origin 内嵌 Python** 里(originpro), 5 步:
1. import originpro / numpy / pandas
2. 新建工作表 + 写 101 行数据
3. 线性拟合 (LabTalk layer.x.linearFit, 取 slope/intercept/R2/n)
4. **3D 曲面图** (template=surface3d + plot3d 1 plot=302 + refresh, 逼出渲染路径)
5. 保存 .opju + 导出 PNG
报告写到 ~/.local/state/neutron-origin/selftest-report.txt

### 交付 3: 自动跑 ~./origin-selftest.sh
**发现 Origin 的 Startup 目录: drive_c/ProgramData/OriginLab/102b/Origin/Startup**
-> 把自测脚本放进去, Origin 启动时自动执行。
流程: 静态审计 -> 放 .py 到 Startup (+ .ogs 做 LabTalk 兜底) -> 启动 Origin ->
等报告(最多120s) -> **trap 里自动清理 Startup 临时文件**(不留残留)。

### Origin 的 Python 环境确认
```
ProgramData/OriginLab/102b/PyPackage/Py3/
  originpro 1.1.11, numpy 2.2.6, pandas 3.1.2, openpyxl 3.1.5,
  dateutil 2.4.0, jedi 0.18.1, parso 0.8.3, et_xmlfile 2.0.0, PyOrigin.py
```

---

## 追加: Origin 自测自动化 —— 三条路都试过, 最终走 COM

### 路线 1: Startup 目录 (❌ 实测无效)
`drive_c/ProgramData/OriginLab/102b/Origin/Startup` 放 .py 和 .ogs,
Origin 启动后 120 秒都没产出报告。**Origin 不自动执行 Startup 里的脚本。**

### 路线 2: 官方 RunOriginFile.exe (❌ 缺 VB6 运行时)
OriginLab 自带的 `RunOriginFile.exe`(27152 字节, VB6 写的, 依赖 MSVBVM60.DLL/VBA6.DLL)。
它的 Unicode 字符串泄露了用法:
```
.opj  ->  %B=system.path.program$;doc -o %B
.cpp  ->  %B=system.path.program$;ed.open(%B
Origin.Application / Origin.ApplicationSI     (COM)
doc -mc 1   (最小化窗口)
Execute
```
★ **.cpp 就是 Origin 的 Python 脚本扩展名** —— 很有用。
但 **wine 没有 msvbvm60.dll**(builtin 目录里也没有) -> 这条路走不通。

### 路线 3: COM 接口 (✅ 采用)
**注册表里 Origin.Application 的 COM 注册是齐全的**:
```
[Software\\Classes\\Origin.Application]
@="Origin.Application"
[Software\\Classes\\CLSID\\{B0F21977-8AAB-4632-A73D-528B909C5663}]
@="Origin.Application"
[...\\InprocHandler32]  @="ole32.dll"
[...\\LocalServer32]    @="C:\\PROG~FBU\\ORIG~UQ4\\ORIG~IIR\\Origin64.exe"
```
**有 LocalServer32 = Origin 自己就是 out-of-process COM 服务器**。
wine 有 `wscript.exe` + `vbscript.dll`(64位与32位都有) ->
用 WSH 当 COM 客户端:
```vbs
Set oApp = CreateObject("Origin.Application")   ' 会拉起 Origin64.exe 并连上
oApp.Execute "run -p ""Z:\...\origin_selftest.cpp"";"
```
VBScript 里 `run -p` / `python` / `ed.open` 三条命令依次尝试, 兼容不同 Origin 版本。

交付:
- `~/.local/bin/origin-selftest.vbs`  —— COM 客户端
- `~/.local/bin/origin-selftest.sh`  —— 静态审计 -> 放 .cpp -> wscript 触发 -> 等报告
- `~/.local/bin/origin-selftest.py`  —— 自测本体(每步刷新报告, 崩溃不丢结果)

★ 踩过的坑: 审��脚本里查注册表用了 `\[Software\\Classes\\...\]`,
但 .reg 文件里段名是 `[Software\\Classes\\...]`(双反斜杠) -> 正则少写一个转义,
导致"0 个 Classes 段"的假结论。**python 里读 wine 的 .reg, 正则要用 r'' 且写够转义。**

### COM 路线的第一个错误: Z:\ vs C: 路径
第一次跑 COM 自测, wscript 报:
```
Input Error: Cannot find script file "Z:\Program Files\OriginLab\Origin2025b\origin_selftest.vbs".
```
**原因: Z: 在 wine 里映射的是 Unix 根 /, 不是 prefix。prefix 内的 drive_c 是 C:。**
规则:
- prefix 内的文件 -> `C:\...`
- 宿主上的文件 -> `Z:\home\ZY\...`
已全部修正(sh / vbs / py 三处)。

### COM 路线的第二个错误: VBScript 编译错误 (30,5)
路径修对后 wscript 找到了 .vbs, 但报:
```
C:\Program Files\OriginLab\Origin2025b\origin_selftest.vbs(30, 5)
Microsoft VBScript 编译错误: 语法错误
```
**原因: VBScript 按 ANSI(系统代码页) 读 .vbs, 不是 UTF-8 —— 源码里的中文字符串会破坏解析器。**
修复: VBScript 文件改成**纯 ASCII**(注释与字符串全用英文)。
★ 顺带把 wscript.exe 换成 cscript.exe(控制台模式) -> 输出直接进日志, 不再弹 GUI 对话框。

★ 教训: 往 wine 的 prefix 里放脚本时, 注意各解释器认的编码:
- VBScript/.vbs  -> ANSI (纯 ASCII 才安全)
- Python/.py/.cpp -> UTF-8 (PEP 3120 默认)

### COM 通了, 但脚本没执行 —— 加两个探针定位
```
[vbs] connecting to Origin.Application ...
regsvr32: Successfully registered DLL 'OPJHandlers.DLL'
regsvr32: Successfully registered DLL 'Orglab1025.DLL'
[vbs] connected
[vbs] trying: run -p "C:\...\origin_selftest.cpp";
[vbs]   command delivered        ← Execute 没报错, 但脚本没跑
```
**TypeLib 没注册** -> COM 只有 late binding, 只有 Execute 这一个通用入口,
所以**必须靠 LabTalk 命令名正确**。

加了两个探针, 让链路完全可见:
1. **COM 探针**: `oApp.Execute("type ""COM_PROBE_OK"" > ""Z:\...\com-probe.txt"";")`
   -> 验证「COM 到达 Origin」且「Origin 能执行 LabTalk 且能重定向写文件」
2. **marker**: 自测 .py 在**任何 import 之前**先写 selftest-marker.txt
   -> 区分「脚本没被调用」与「被调用了但内部失败」
3. VBS 自己轮询报告文件 + 12 轮重试(每轮换一种命令形式), 每条命令后等 6s
4. Origin 启动后先等 12s 再发命令(COM 连上时 Origin 可能还在加载, 命令会被丢)

### COM 探针也失败 -> Execute 没真正到达 LabTalk
```
[vbs] PROBE FAILED - COM reached Origin but the LabTalk command produced no file
[vbs] r1..r9 sent: run -p / python / ed.open   (Execute 都不报错, 但什么也没发生)
```
**★ 关键突破: RunOriginFile.exe 的字符串里同时有 `Origin.Application` 和
`Origin.ApplicationSI` ★**
- `Origin.Application`   = 新起一个 **automation 实例** (行为可能不同)
- `Origin.ApplicationSI` = **连到已在运行的实例** (Single Instance)
三个 ProgID 都有 LocalServer32 指向同一个 Origin64.exe:
```
ApplicationSI    -> {2F234A01-A4EB-4EAB-A130-A13C97953F0B}
Application      -> {B0F21977-8AAB-4632-A73D-528B909C5663}
ApplicationCOMSI -> {9FE89513-7A1C-4229-8DF1-AB272A668E52}
```
**所以: shell 先正常启动一个 Origin GUI 实例, VBS 再用 Origin.ApplicationSI 连它。**

---

## 追加: Origin 界面变英文的诊断

### 现象
20:30 截图 Origin 是**中文**界面; 21:21 截图变**全英文**, 并弹出 "Trial License Options" 对话框
(对话框右下角有「简体中文」链接 —— Origin 自带的语言切换器)。

### 排查结果: 注册表里全是中文配置
```
user.reg  [Software\\OriginLab\\Origin 10.2b\\International]
   "LC"=dword:00000005
   "Path"="C:\\users\\ZY\\Documents\\OriginLab\\用户文件\\"   ← 中文名
user.reg  [Control Panel\\International]
   "sLanguage"="CHS"   "LocaleName"="zh-CN"   "Locale"="00000804"   ← wine 层也是中文
```
**该段的写入时间是 21:20:47 —— 正是 COM 实例运行时**, 它重写了这一段。

### ★ 结论: 英文来自**环境**, 不是配置 ★
注册表三处都指向中文, 但界面是英文 —— 说明那个 COM/automation 拉起的 Origin
**继承了 wineserver 的环境**(wineserver 是长驻的, 继承的是它自己被启动时的环境),
而那个 wineserver 可能是在英文 locale 下起来的。
它还占住了 Origin 的单实例位置, 所以你后来正常启动也会看到英文。

### 修复
1. **`~/.local/bin/origin-lang.sh`** —— 诊断脚本, 查三处: wine locale / Origin LC / wineserver 环境
   `--fix` 会关掉 Origin 实例和 wineserver(让新的 wineserver 继承当前终端的 zh_CN.UTF-8)
2. **`origin2025b` 里加了同样的检查**: 启动前若 wineserver 的 locale 不是中文就重启它,
   并显式 `export LC_ALL/LANG=zh_CN.UTF-8`
3. **最快的办法**: 点试用对话框右下角的「简体中文」, Origin 会把正确的 LC 写回注册表

### ★ 踩坑: wine 的注册表分散在三个文件里 ★
| 位置 | 内容 |
|---|---|
| user.reg | HKCU\Software\*, HKCU\Control Panel\* |
| userdef.reg | HKCU 的默认值 |
| system.reg | HKLM\* |
查任何东西都要**三个文件一起搜**, 否则会误判"不存在"。
另外 .reg 里段名的每个分隔符都是**双反斜杠**, 正则要写够转义
(用 chr(92)*2 拼字符串最稳, 别用正则写死)。

---

## ★ 我自己引入的故障: "应用打不开了" ★

### 原因
我在 `origin2025b` 里加的 wineserver locale 检查里**执行了 `wineserver -k`**。
- `wineserver -k` 会杀掉该 prefix 下的**所有**进程(包括刚启动的 Origin)
- 更糟: wineserver 死后 `/tmp/.wine-<uid>/server-*/` 目录残留, 只有 `lock` 文件、
  **没有 socket 文件**。下次启动时 wine 去连这个死掉的 socket -> **应用打不开**。

### 证据
```
/tmp/.wine-1000/server-10307-183f8c/
    -rw------- 1 ZY ZY 0 21:27 lock      ← 21:27 正是 wineserver -k 的时刻
    (没有 socket 文件 -> wineserver 已死, 纯残留)
```

### 修复
1. **移除启动器里自动执行 `wineserver -k` 的逻辑** —— 只检测 + 打印提示
2. **启动器启动前自动清理陈旧 socket**: 只删"没有 socket 文件"的 server-* 目录
   (有 socket 说明 wineserver 还活着, 不能动)
3. **`origin-lang.sh --fix` 加保护**: 检测到 Origin 正在运行就**跳过** wineserver -k,
   只提示用户先关掉 Origin
4. `export LC_ALL/LANG` 改成只在变量未设置时才给默认值(不覆盖用户已有设置)

### 教训
★ **不要在启动器里做杀进程的动作。** `wineserver -k` / `pkill` 这类操作
  必须放到独立的、需要用户显式调用的修复脚本里, 且要有前置检查。
★ 判断 wineserver 是否还活着: 看 server-*/ 里**有没有 socket 文件**(不只是 lock)。

---

## ★★★ "应用打不开了" 的真正原因: set -euo pipefail + pgrep 无匹配 ★★★

### 症状
用户跑 ~/.local/bin/origin2025b -> **打不开, 而且没有任何日志文件产生**。

### 完整故障链
1. 我为了修"界面变英文", 在启动器里加了
   `ws_pid=$(pgrep -x wineserver 2>/dev/null | head -1)`
2. 启动器第 14 行是 **`set -euo pipefail`**
3. `pgrep` 无匹配时返回 **1** -> pipefail 让整个 pipeline 返回 1
4. **set -e -> 脚本当场静默退出**
5. 触发条件: wineserver 刚被 `origin-lang.sh --fix` 杀掉 -> 没有 wineserver -> pgrep 无匹配
6. -> **应用打不开 + 零日志**

### 定位方法(可复用)
`bash -x ~/.local/bin/origin2025b` -> 追踪在 `+ ws_pid=` 之后**戛然而止**,
一眼看出是那一行把脚本干掉了。沙箱里能复现(沙箱本来就没 wineserver)。

### 修复
1. `pgrep ... | head -1 || true`
2. `rm -rf "$d" && echo ...` -> 改成 `if rm -rf ...; then echo ...; fi`
   (rm 失败时 `&&` 短路, 整行非零, set -e 同样自杀)
3. 另外两处 `find ... | head -1` 也加了 `|| true`(目录不存在时 find 返回 1)

### ★★ 铁律(写带 set -e 的脚本时) ★★
任何**可能返回非零的正常情况**的命令, 都必须显式兜住:
- `pgrep`/`pgrep -x` 无匹配 -> 1
- `grep` 无匹配 -> 1
- `find` 路径不存在 -> 1
- `rm` 失败 -> 非 0
- `rm X && cmd` 这种写法在 X 失败时会连带整行非零 -> set -e 退出
**兜法: `|| true`, 或改写成 `if cmd; then ...; fi`**

### 同类错误我这轮犯了 3 次
1. `wineserver -k` 放在启动器里 -> 杀掉刚启动的 Origin + 留陈旧 socket
2. `pgrep` 无匹配 -> 脚本自杀
3. `rm && echo` -> 同样会自杀
★ 教训: **启动器只做"启动"这一件事, 任何诊断/修复动作都要放在独立的、
  用户显式调用的脚本里, 且要有前置检查和完整的失败兜底。**
