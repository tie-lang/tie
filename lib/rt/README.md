# lib/rt —— tie 运行时

以库形式静态链接进单一二进制：调度、GC、表、channel、同步、生成器。

## 构建（按需多成员归档，推荐）

```powershell
cd lib/rt
pwsh -File build_rt.ps1
```

`build_rt.ps1` 把运行时切成 7 个独立归档成员，链接器按未解析符号自动提取
（只用表的程序不会带入 spawn/GC/生成器/channel/WaitGroup）：

| 成员 | 职责 |
| --- | --- |
| `tbl` | 表容器 `tl_tbl$*` + `value_bridge`（全局唯一一份） |
| `sync` | 同步原语 `tl_sync$*` |
| `vec` | 裸向量 `tl_vec$*` |
| `exec` | spawn/yield 调度、GC、显式并行池 |
| `chan` | channel `trm_lite_chan$*` |
| `wg` | WaitGroup `trm_lite_wg$*` |
| `gen` | 生成器/惰性流 `trm_lite_gen$*` + `Stream$*` |

依赖收敛：`exec`/`gen` 内联的 `tl_tbl$*` 定义在编译前剥除，引用统一落到
`tbl` 成员；其余共享实现按导出前缀 internalize + GlobalDCE，避免成员间撞符号。

## 装载策略

- `tiec ...`（默认，等价 `--rt=auto`）：静态库按未解析符号按需提取成员；
- `tiec ... --rt=full`：whole-archive 强制装载全部成员（对照/排查，产物更大）。

## 全量入口（兼容）

`src/trm_lite.run.tie` 仍保留为单编译单元聚合入口（不切片）：

```bash
cd lib/rt
../../_local_only/bin/tiec.exe src/trm_lite.run.tie -o trm_lite_full.a
```

编译器构建时用 `TIE_TRM_LITE_LIB=<仓根>/lib/rt/trm_lite.a` 链接；默认归档为
`build_rt.ps1` 产出的多成员版本。
