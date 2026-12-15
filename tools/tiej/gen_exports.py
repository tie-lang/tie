#!/usr/bin/env python3
"""生成 JIT 宿主可执行产物的导出定义。

JIT 代码通过进程符号解析调用运行时函数，可执行产物的静态符号默认不在
导出表里。本脚本从运行时静态库的符号表自动生成导出定义，避免手写白名单
在运行时新增函数后漏导出。

用法：
    python gen_exports.py <运行时静态库> <输出 .def>

产物只写 EXPORTS 段：写 LIBRARY 会让链接器把产物标成 DLL，Windows 拒绝
直接执行。可执行产物的导出定义不需要库名。

只导出 external 符号（nm 的大写 T/D/B/R/W）：
    小写 t/d/b/r 是 local 符号，COFF 里作用域限于所属目标文件，链接器无法
    把它写进产物导出表——列进 EXPORTS 会直接得到 LNK2001「无法解析的外部
    符号」并以 LNK1120 终止。lib/rt/build_rt.ps1 对成员做 internalize 之后，
    各成员的内部状态（g_sdq_*、g_roots、gg_alloc 等）全部降为 local，属于
    实现细节，本就不该跨 JIT 边界暴露。
"""
import subprocess
import sys


def read_symbols(lib: str) -> str:
    for tool in ("llvm-nm", "nm"):
        try:
            r = subprocess.run([tool, "--defined-only", lib],
                               capture_output=True, text=True)
        except FileNotFoundError:
            continue
        if r.returncode == 0 and r.stdout:
            return r.stdout
    return ""


def main() -> int:
    if len(sys.argv) != 3:
        print("用法: gen_exports.py <运行时静态库> <输出 .def>", file=sys.stderr)
        return 2
    lib, out = sys.argv[1], sys.argv[2]
    text = read_symbols(lib)
    if not text:
        print("无法读取静态库符号表（需要 llvm-nm 或 nm）", file=sys.stderr)
        return 1

    # 同名符号在库里可能既有 external 又有 local 副本：build_rt.ps1 会把共享
    # 实现在不导出它的成员里私有化（如 tl_vec$vec_reserve：vec 成员 external，
    # chan/exec/wg 成员各带一份 local）。此时链接器取 external 那份，能导出。
    # 故按「名字 → 是否见过 external」聚合，不能用先到先得的集合判断。
    funcs, data = set(), set()
    local_only = set()
    for line in text.splitlines():
        cols = line.split()
        if len(cols) < 3:
            continue
        kind, name = cols[1], cols[2]
        if not name or name.startswith("."):
            continue
        # 大写 = external（可导出）；小写 = local（仅当该名没有 external 副本
        # 时才算真私有，链接器看不到它）。
        if kind in ("T", "W"):
            funcs.add(name)
            local_only.discard(name)
        elif kind in ("D", "B", "R"):
            data.add(name)
            local_only.discard(name)
        elif kind in ("t", "d", "b", "r"):
            local_only.add(name)

    # JIT 模块里的分配与内存操作同样走进程符号解析。宿主若静态链接 CRT，
    # 运行时释放与 JIT 分配会落在不同堆，触发堆损坏；显式导出宿主实现
    # 可保证两侧使用同一套堆。
    funcs |= {"malloc", "free", "calloc", "realloc", "memcpy", "memset"}
    data -= funcs
    hidden = len(local_only - funcs - data)

    # 定锚：JIT 侧必须能解析到运行时对象层。若运行时库被换成一份把桥也
    # internalize 掉的产物，导出表会只剩 libc，产物能链接、selftest 里纯算术
    # 用例也过，却在第一个表/字符串调用上崩——那是最难定位的一种坏。此处
    # 在构建期响亮拒绝，把失败提到最早的可判点。
    anchors = ("tie_vb_value_len", "tie_vb_handle_len", "tl_tbl$tbl_len")
    lost = [a for a in anchors if a not in funcs]
    if lost:
        print("运行时库中没有可导出的 JIT 运行时符号：%s\n"
              "该库可能被整体 internalize，换成含 external 桥符号与 tl_tbl$* 的产物。"
              % "、".join(lost), file=sys.stderr)
        return 1

    with open(out, "w", encoding="ascii", newline="\n") as f:
        f.write("EXPORTS\n")
        for name in sorted(funcs):
            f.write("    " + name + "\n")
        for name in sorted(data):
            f.write("    " + name + " DATA\n")
    print("导出函数 %d 个、数据 %d 个 -> %s（跳过纯 local 符号 %d 个）"
          % (len(funcs), len(data), out, hidden))
    return 0


if __name__ == "__main__":
    sys.exit(main())
