# 文档索引

## 目录结构

| 路径 | 内容 |
|---|---|
| [`../README.md`](../README.md) | 主文档：快速开始、问题详解、踩坑清单、排障方法论 |
| [`00-environment.md`](00-environment.md) | 环境要求、Neutron 部署、prefix 结构、硬件与渲染 |
| [`troubleshooting.md`](troubleshooting.md) | 按症状索引的排障手册 |

## 建议阅读顺序

1. **只是想装起来用** → 直接看 [README 的快速开始](../README.md#快速开始)，第 3、4 步不能省
2. **装不起来 / 内存暴涨** → [README 的问题详解](../README.md#问题详解850-mib秒-的内存暴涨) + [troubleshooting.md](troubleshooting.md)
3. **想理解 Neutron 定制 wine 的特殊性** → [00-environment.md](00-environment.md)
4. **想复现这次排查** → `../scripts/experiments/` 下的矩阵脚本 + 本文末尾的「一次完整排查的记录」

## 本次排查的时间线（2026-12-07）

| 阶段 | 做了什么 | 得到什么 |
|---|---|---|
| 1 | 怀疑 EGL / Wayland / 显存 | 全部排除 —— 那些改动都不是主因 |
| 2 | `WINEDEBUG=+loaddll` 抓 2.2 MB 日志 | 看到 4123 次重复的 `import_dll` 错误 |
| 3 | 画级联失败链 | 定位到 VC++ 这一环 |
| 4 | 查 DLL 依赖（objdump） | 看到 `api-ms-win-crt-*` 依赖 |
| 5 | 查 wine 的 API set 表 | ntdll 里 0 次出现 → 怀疑 wine 不支持 |
| 6 | 查 AutoCAD/PS 的 prefix 做对照 | 文件一模一样 → 排除"文件缺失" |
| 7 | 装 UCRT 转发器（Wine Bug 39437 的方案） | 错误数没降 → 排除"转发器缺失" |
| 8 | 查 user.reg 的 DllOverrides | **发现 `"vcruntime140"=""`** |
| 9 | 改成 `native,builtin` | **import_dll 错误归零** |

**教训**：第 8 步之前的所有实验都建立在"大小写 / 转发器 / 架构"这些假设上，而真正的根因只是一个注册表里的空字符串。**在动环境之前，先把错误日志读透。**

## 一次完整排查的记录

`scripts/experiments/` 下是那几轮矩阵式对比脚本。它们的价值不在于"能用"，而在于**记录了当时试过哪些组合、各自的结果如何**：

| 脚本 | 试了什么 | 结论 |
|---|---|---|
| `origin-fix-matrix.sh` | 显式 override / 移走 apisetschema / builtin 模式 | 显式 override 有效（错误降 89%），但**Origin 根本没启动** |
| `origin-fix-matrix2.sh` | 用 wine builtin 的 PE 覆盖 VC++ | 架构搞错（64 位 PE 塞进 syswow64）→ 全部失败 |
| `origin-fix-matrix3.sh` | 修正架构 + 只统计 Origin 自身的错误 | 仍然失败 |
| `origin-fix-matrix4.sh` | VC++ 走 builtin vs native | 仍然失败 |

**这几轮都不是"修好了"，而是"把错误藏起来了"** —— 错误数下降是因为 wine 服务进程先崩了，Origin 压根没跑。判断成败要看**模块数**和**进程是否真的启动**，不能只看错误数。
