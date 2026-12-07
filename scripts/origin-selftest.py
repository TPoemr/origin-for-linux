# -*- coding: utf-8 -*-
"""
Origin 2025b 功能自测 —— 在 Origin 内嵌 Python 里运行
=====================================================

用法 (Origin 窗口 → 脚本窗口 → 新建 → 粘贴下面这行 → 运行):
    exec(open(r'Z:\home\ZY\.local\bin\origin-selftest.py', encoding='utf-8').read())

或者把本文件拖进 Origin 窗口。

测什么:
    1. originpro / numpy / pandas 导入
    2. 新建工作表 + 写入数据
    3. 线性拟合 (分析引擎)
    4. **3D 曲面图** (渲染路径 —— 最能考验 GPU/ANGLE 那一环)
    5. 保存工程 (.opju) + 导出 PNG
    6. 汇总报告写到 Z:\\home\\ZY\\.local\\state\\neutron-origin\\selftest-report.txt
"""
import os
import sys
import time
import traceback

REPORT = r"Z:\home\ZY\.local\state\neutron-origin\selftest-report.txt"
MARKER = r"Z:\home\ZY\.local\state\neutron-origin\selftest-marker.txt"
_results = []

# ★ 最先写 marker —— 用来区分「脚本根本没被调用」和「被调用了但内部失败」。
#   这一步在任何 import 之前, 连 import originpro 失败也能留下痕迹。
try:
    with open(MARKER, "w", encoding="utf-8") as f:
        f.write("selftest script entered at %s\n" % time.strftime("%Y-%m-%d %H:%M:%S"))
        f.write("argv=%r\n" % (sys.argv,))
        f.write("exe=%r\n" % (sys.executable,))
except Exception:
    pass


def step(name):
    """装饰器: 跑一步, 记录成功/失败与耗时。每步结束立即落盘, 崩溃也不丢结果。"""
    def deco(fn):
        def wrapper(*a, **kw):
            t0 = time.time()
            try:
                r = fn(*a, **kw)
                dt = time.time() - t0
                _results.append((name, "PASS", "%6.2fs  %s" % (dt, r if r else "")))
                print("[PASS] %-22s %6.2fs  %s" % (name, dt, r if r else ""))
                save_report()
                return r
            except Exception as e:
                dt = time.time() - t0
                tb = traceback.format_exc(limit=3)
                _results.append((name, "FAIL", "%6.2fs  %s" % (dt, e)))
                print("[FAIL] %-22s %6.2fs  %s" % (name, dt, e))
                print(tb)
                save_report()
                return None
        return wrapper
    return deco


# ---------------------------------------------------------------- 1
@step("import originpro")
def t1():
    import originpro as op
    import numpy as np
    import pandas as pd
    return "originpro %s / numpy %s / pandas %s / py%s" % (
        op.__version__ if hasattr(op, "__version__") else "?",
        np.__version__, pd.__version__, sys.version.split()[0])


# ---------------------------------------------------------------- 2
@step("新建工作表+写数据")
def t2():
    import numpy as np
    import originpro as op
    op.set_show()
    wks = op.new_sheet("SelfTest", lname="SelfTest")
    x = np.linspace(0, 10, 101)
    y = 3.0 * x + 7.0
    wks.from_np(x, y, names=("X", "Y"))
    return "101 行写入 %s" % wks.col_labels[0]


# ---------------------------------------------------------------- 3
@step("线性拟合")
def t3():
    import originpro as op
    op.set_show()
    wks = op.find_sheet("SelfTest")[0]
    gl = op.new_graph(template="origin")          # origin 模板 = 散点+拟合
    gl.add_plot(wks, col=1, x=0)
    # 用 LabTalk 做线性拟合 (比 python API 通用)
    ip = op.find_graph(gl)
    res = ip.lt_exec("layer.x.linearFit(1)")      # 1 = 列 Y
    fit = ip.lt_exec("layer.x.fitY()")
    npts = ip.lt_exec("layer.x.n")
    slope = ip.lt_exec("layer.x.slope")
    icpt = ip.lt_exec("layer.x.intercept")
    r2 = ip.lt_exec("layer.x.rsquare")
    return "slope=%.4f intercept=%.4f R2=%.6f n=%s" % (
        float(slope), float(icpt), float(r2), npts)


# ---------------------------------------------------------------- 4  渲染路径
@step("3D 曲面图 (渲染路径)")
def t4():
    import numpy as np
    import originpro as op
    op.set_show()
    wks = op.new_sheet("Surface", lname="Surface")
    xx = np.linspace(-5, 5, 41)
    yy = np.linspace(-5, 5, 41)
    X, Y = np.meshgrid(xx, yy)
    Z = np.sin(np.sqrt(X ** 2 + Y ** 2))
    wks.from_np(X.ravel(), Y.ravel(), Z.ravel(), names=("X", "Y", "Z"))
    gl = op.new_graph(template="surface3d")
    ip = op.find_graph(gl)
    ip.lt_exec("worksheet -p Surface; plot3d 1; plot=302;")   # 302 = 三维曲面
    # 强制重绘, 让渲染路径真正跑起来
    ip.lt_exec("layer -i 1; refresh;")
    time.sleep(2)
    layer = ip.lt_exec("layer.count")
    return "图层数=%s (3D 曲面已建立并重绘)" % layer


# ---------------------------------------------------------------- 5
@step("保存工程+导出PNG")
def t5():
    import originpro as op
    op.set_show()
    out = r"Z:\home\ZY\.local\state\neutron-origin\selftest.opju"
    op.save_project(out)
    png = r"Z:\home\ZY\.local\state\neutron-origin\selftest.png"
    ip = op.find_graph()
    ok = False
    if ip:
        try:
            ip.lt_exec('expGraph type:=png filename:="%s";' % png)
            ok = True
        except Exception:
            pass
    size = os.path.getsize(out) if os.path.exists(out) else 0
    return "工程 %d bytes, PNG 导出=%s" % (size, ok)


# ---------------------------------------------------------------- 汇总
def save_report():
    """把当前结果落盘 —— 每步都调, 中途崩溃也不丢"""
    npass = sum(1 for _, s, _ in _results if s == "PASS")
    lines = ["Origin 2025b 自测报告  " + time.strftime("%Y-%m-%d %H:%M:%S"),
             "=" * 62]
    for name, st, det in _results:
        lines.append("%-5s %-24s %s" % (st, name, det))
    lines.append("-" * 62)
    lines.append("通过 %d / %d" % (npass, len(_results)))
    lines.append("(本文件每步刷新)")
    try:
        d = os.path.dirname(REPORT)
        if d and not os.path.isdir(d):
            os.makedirs(d)
        with open(REPORT, "w", encoding="utf-8") as f:
            f.write("\n".join(lines))
    except Exception:
        pass


def summary():
    print("\n" + "=" * 60)
    print(" Origin 2025b 自测汇总")
    print("=" * 60)
    npass = sum(1 for _, s, _ in _results if s == "PASS")
    for name, st, det in _results:
        mark = "✅" if st == "PASS" else "❌"
        print(" %s %-24s %s" % (mark, name, det))
    print("-" * 60)
    print(" 通过 %d / %d" % (npass, len(_results)))
    save_report()
    print("\n 报告已写入: " + REPORT)
    print("=" * 60)
    return npass == len(_results)


# ---------------------------------------------------------------- 跑
print("Origin 2025b 功能自测开始\n")
t1(); t2(); t3(); t4(); t5()
allok = summary()
print("\n结论: " + ("全部通过 ✅" if allok else "有失败项, 见上面 ❌"))
