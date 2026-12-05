# tie

tie 是一门静态类型的通用编程语言：源码编译为原生程序，编译器自身也用它写成。
本仓是语言的单一主体——前端、中间表示、代码生成、运行时、标准库、工具链都在这里，
678 个 `.tie` 源文件（不含测试与本地目录）。

目标是全领域通用：脚本、服务、命令行、库、界面、数据与嵌入式用同一种语法，
不为换领域换语言。

## 语言要点

| 方面 | 做法 |
| --- | --- |
| 文件角色 | 头部一行 `type tie<角色>` 声明用途，编译器据此分派解析与生成 |
| 参数约定 | `ref` / `immut` / `move` 写在参数位，读签名即知参数会被怎样对待 |
| 数据结构 | 表（`table<T>`）与映射（`map<K,V>`）是内置值类型，写前复制、句柄独占时原地改 |
| 不安全 | 能力域 + 编译期凭据：`unsafe` 只在标注域内可用，授权不随导入扩散，零运行时开销 |
| 错误处理 | 可空类型与 `Result` 显式化；panic 可被 `catch_panic` 捕获，越界与容量越限都是可见失败 |
| 宏 | 准引用 + 插值，宏定义是普通 tie 代码 |
| 后端 | tieir 中间表示 → LLVM；AOT 编译、JIT 会话、解释执行三条路径共用同一前端 |

角色一览：`logic`（可执行程序）、`class` / `lib`（库）、`tsc`（脚本，解释执行）、
`data`（纯数据）、`ui`（界面）、`db`、`port`（接口）、`ir`、`test`、`bench`、`zd`（结构化二进制）。

## 快速开始

前置：Windows x86-64 或 Linux x86-64；LLVM 工具链（`clang`、`opt`、`llvm-ar`、`llvm-nm`
与 LLVM-C 头文件/导入库）；一个可用的 `tiec` 作为引导编译器（见 Releases）。

```bash
export TIE_LIB_ROOT=$PWD
TIEC=/path/to/tiec          # 引导编译器，用绝对路径
mkdir -p build

# 1. 运行时：编译器自身链接时需要它
(cd lib/rt && "$TIEC" src/trm_lite.run.tie -o trm_lite.a --no-warn)
export TIE_TRM_LITE_LIB=$PWD/lib/rt/trm_lite.a

# 2. 编译器：用引导编译器编译仓内编译器源码
"$TIEC" tools/tiec/src/driver.tie -l2 -t0 --no-warn --no-cache -o build/tiec.exe

# 3. 跑第一个程序
build/tiec.exe examples/hello.tie -o build/hello.exe
build/hello.exe
```

`-l2` 是后端优化档、`-t0` 是中端档；热路径用 `-l3 -t3`，`--release` 等价于
`-t3 -l3 -Werror`。编译产物不接受并发编译（缓存与工作目录共享），一次只跑一个。

JIT 通道另有构建步骤（`tools/tiej/build.py`，需要 Python 3）：

```bash
python tools/tiej/build.py --tiec build/tiec.exe --llvm-prefix "$LLVM_PREFIX" --selftest
build/tiej.exe examples/hello.tie main      # 进程内编译并直接调用
```

运行时只需 LLVM-C 动态库在 `PATH` / `LD_LIBRARY_PATH` 中；JIT 不启动外部编译器进程。

## 语言示例

```tie
type tie<logic>

// 参数约定写在类型前：ref 让形参改动写回调用处。
func sum_of(xs: ref table<i64>) -> i64 {
    var s = 0
    for i in 0..len(xs) {
        s = s + xs[i]
    }
    return s
}

func main() {
    var xs: table<i64> = table_new_i64()
    table_push(xs, 3)
    table_push(xs, 1)
    table_push(xs, 2)
    var ys = xs -> seq_sort()
    println("共 " + to_string(len(ys)) + " 项，合计 " + to_string(sum_of(ys)))
}
```

`->` 把左侧值交给右侧函数，串起来就是管道；`h"..."` 是显式开启的插值字符串，
普通字符串里的花括号保持字面。表是值语义：赋值与传参先复制，句柄独占时才原地改。

## 仓内布局

| 路径 | 内容 |
| --- | --- |
| `lib/front` | 词法、语法、前端：源码 → AST（**语法本体所在**） |
| `lib/sema` `lib/ast` | 符号与类型检查、语法树契约 |
| `lib/ir` `lib/codegen` `lib/backend` | tieir、AST → tieir、tieir → LLVM IR |
| `lib/jit` | LLVM-C 垫片与 LLJIT 会话（JIT 通道） |
| `lib/interp` `lib/rt` `lib/diag` `lib/support` | 解释器内核、运行时薄核、诊断、内部化与文件设施 |
| `std/` `ext/` `sys/` `rdu/` | 标准库、扩展库、平台库、嵌入式库 |
| `tools/` | 编译器与各工具（见下） |
| `examples/` | 75 个示例：从 hello、HTTP 服务到 JPEG/Brotli 编解码、机器学习、UEFI |
| `data/locale/` | 诊断信息国际化（en-US / zh-CN / zh-TW） |

跨库引用写全名（`tie.ir::x`），文件内 `namespace` 写在 import 之后，`/std/*` 这类
绝对导入以 `TIE_LIB_ROOT` 为根。

## 工具

| 工具 | 用途 |
| --- | --- |
| `tools/tiec` | 编译器：`logic` 源码 → 原生产物；门禁脚本在 `tools/tiec/scripts/` |
| `tools/tiej` | JIT 驱动：源码 → 进程内编译 → LLJIT → 按符号调用 |
| `tools/tiep` | 重型 `tsc` 解释器：执行脚本 |
| `tools/tiel` | 轻量解释器：可嵌入宿主，也可单独当脚本壳 |
| `tools/tshell` | 命令行壳：REPL、脚本运行时、值管道 |
| `tools/diag` | 崩溃诊断、剖析器、DAP 调试适配器 |
| `tools/release` | 发行说明生成器 |
| `tools/ci` | 依赖方向门禁（只允许内置库与 `lib/`） |
| `tools/spec-gate` | 规范一致性门禁：文法指纹与语料（见下） |

构建其余工具：

```bash
build/tiec.exe tools/tiep/main.tie -o build/tiep.exe
build/tiec.exe tools/tiel/src/shell.tie -o build/tiel.exe
build/tiec.exe tools/tshell/src/tsh_main.tie -o build/tsh.exe
```

回归用 tshell 跑，需要已构建的 `tiec`：

```bash
tsh -f tools/tiec/scripts/regress-s21.tsh.tie ".\build\tiec.exe"
```

## 规范与一致性

语法规范是独立仓 [tie-spec](https://github.com/tie-lang/tie-spec) 的 PDF，随实现修订。
规范是**参考手册**，不定义文法：语法本体是 `lib/front`（记号表、保留字表、解析形态），
冲突时以本体为准。

文档与本体的偏离不靠人读发现，靠门禁：

```sh
<tsh> -f tools/spec-gate/gate.tsh.tie
```

- **指纹**：从 `lex_tokdefs.tie` 的记号表与 `lex_symtab.tie` 的保留字表重算 SHA-256，
  与规范 §15.9 钉住的值比对——改了记号或关键字而文档没跟上，即失败。
- **语料**：`tie-spec/source/20262/corpus/` 的每条完整可编译单元按文件头 `//@expect`
  断言编译与运行结果，覆盖靠实测计数，不写成口号。

## 状态与边界

- 语法仍在演进，**不建议用于生产**；版本与变更以规范与提交历史为准。
- AOT 主线可用（编译器自举、标准库、示例全覆盖）；JIT 通道是实验性的，
  目前用于验证 tieir → LLVM 的低层链路。
- 平台主力是 Windows（构建脚本与门禁以 Windows 路径书写），Linux 分支在构建脚本里，
  未作为每条改动的必测项。
- 未实现或半实现的构造不写进规范：规范只描述实现里真实存在的语法。

## 许可

Tie Public License v2.3（TPL），见 `LICENSE`；协议模板见 `tpl.txt`。
用 tie 写的程序归你自己，无署名义务。
