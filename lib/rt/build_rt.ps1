param(
    [string]$Tiec = "",
    [string]$Out = "trm_lite.a",
    [string]$LlvmBin = "",
    [switch]$Keep
)
# build_rt.ps1 —— 构建按需运行的 trm_lite 多成员静态库。
# ============================================================
# 成员划分（链接器按未解析符号自动提取，未被引用的成员不进最终二进制）：
#   tbl   表运行时 tl_tbl$* + value_bridge（stateful，唯一一份）
#   sync  同步原语 tl_sync$*
#   vec   裸向量 tl_vec$*（tl_tbl 布局辅助私有化）
#   exec  spawn/yield 调度、GC、显式并行池（trm_lite_sched$/gc$/ppool$）
#   chan  channel（trm_lite_chan$*）
#   wg    WaitGroup（trm_lite_wg$*）
#   gen   生成器/惰性流（trm_lite_gen$* + Stream$*）
#
# 依赖收敛规则：exec/gen 内联的 tl_tbl$* 定义在编译前剥除，引用统一落到
# tbl 成员（表句柄/池状态必须全局唯一，不能每个成员各带一份）。其余共享
# 实现（vec/sync/布局辅助）在可选成员里私有化（internal）后做 GlobalDCE，
# 只保留真正可达的代码，既不在成员间撞符号，也不让 chan/wg 拉入整份 tbl。
#
# 用法：pwsh -File lib/rt/build_rt.ps1 [-Tiec <path>] [-Out trm_lite.a]
# 环境：TIEC / TIE_LLVM_HOME 可指定工具位置；默认用仓内 _local_only/bin/tiec.exe
#       与 TIE_LLVM_HOME\bin（或 PATH / D:\LLVM\bin）的 LLVM 工具。

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot

function Find-Exe([string]$name, [string[]]$cands) {
    foreach ($c in $cands) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw "找不到 $name；请设置 TIE_LLVM_HOME 或把它加入 PATH"
}

if (-not $Tiec) {
    $Tiec = $env:TIEC
}
if (-not $Tiec) {
    $c = Join-Path $root "..\..\_local_only\bin\tiec.exe"
    if (Test-Path $c) { $Tiec = $c }
}
if (-not $Tiec -or -not (Test-Path $Tiec)) {
    throw "找不到 tiec；用 -Tiec <path> 或环境变量 TIEC 指定"
}

$llvmCands = @()
if ($LlvmBin) { $llvmCands += $LlvmBin }
if ($env:TIE_LLVM_HOME) { $llvmCands += (Join-Path $env:TIE_LLVM_HOME "bin") }
$llvmCands += "D:\LLVM\bin"
$Clang = Find-Exe "clang" @($llvmCands | ForEach-Object { Join-Path $_ "clang.exe" })
$Opt = Find-Exe "opt" @($llvmCands | ForEach-Object { Join-Path $_ "opt.exe" })
$Extract = Find-Exe "llvm-extract" @($llvmCands | ForEach-Object { Join-Path $_ "llvm-extract.exe" })
$Lib = Find-Exe "llvm-lib" @($llvmCands | ForEach-Object { Join-Path $_ "llvm-lib.exe" })

$build = Join-Path $root "_rtbuild"
New-Item -ItemType Directory -Force $build | Out-Null

# 成员定义：Entry=聚合入口；StripTbl=剥除内联的 tl_tbl$* 定义；
# Exports=需要保持 external 的符号前缀（其余定义 internal + GlobalDCE）。
$members = @(
    # tbl 成员用 -O2 + -march=native：向量化扫描家族（tbl_vec_find_i64/rfind/scan_*）
    # 需要 SLP/LoopVec（-O2 起）与宿主向量宽度（-march=native）——通用 x86-64 的
    # 成本模型会判「向量化不划算」而拒绝。其余成员维持 -O1。
    @{ Name = "tbl";  Entry = "src/rt_tbl.tie";  StripTbl = $false; Exports = $null; Opt = "O2"; March = "native" },
    @{ Name = "sync"; Entry = "src/rt_sync.tie"; StripTbl = $false; Exports = $null },
    @{ Name = "vec";  Entry = "src/rt_vec.tie";  StripTbl = $false; Exports = @("tl_vec$") },
    @{ Name = "exec"; Entry = "src/rt_exec.tie"; StripTbl = $true;  Exports = @("trm_lite_sched$", "trm_lite_gc$", "trm_lite_ppool$") },
    @{ Name = "chan"; Entry = "src/tl_chan_lib.tie"; StripTbl = $false; Exports = @("trm_lite_chan$") },
    @{ Name = "wg";   Entry = "src/wg_lib.tie";   StripTbl = $false; Exports = @("trm_lite_wg$") },
    @{ Name = "gen";  Entry = "src/tl_gen_lib.tie"; StripTbl = $true; Exports = @("trm_lite_gen$", "Stream$") }
)

$objs = @()
$objNames = @()
foreach ($m in $members) {
    $name = $m.Name
    $ll = Join-Path $build "$name.ll"
    Write-Host "[rt] $name.ll <- $($m.Entry)"
    Push-Location $root
    try {
        & $Tiec $m.Entry -o $ll --emit-ir --no-warn
        if ($LASTEXITCODE -ne 0) { throw "tiec 生成 $name.ll 失败" }
    } finally {
        Pop-Location
    }

    function Get-Defs([string]$path) {
        Get-Content $path | Select-String -Pattern '^define .*@([^ (]+)\(' |
            ForEach-Object { $_.Matches[0].Groups[1].Value.Replace('"', '') } |
            Select-Object -Unique
    }

    $defs = Get-Defs $ll
    if ($m.StripTbl) {
        $tbl = $defs | Where-Object { $_ -like 'tl_tbl$*' }
        if ($tbl.Count -gt 0) {
            $xargs = @()
            foreach ($f in $tbl) { $xargs += "--func=$f" }
            $stripped = Join-Path $build "$name.stripped.ll"
            & $Extract --delete @xargs $ll -S -o $stripped
            if ($LASTEXITCODE -ne 0) { throw "llvm-extract 剥离 $name 的 tl_tbl 定义失败" }
            $ll = $stripped
            $defs = Get-Defs $ll
        }
    }
    if ($m.Exports) {
        $pub = $defs | Where-Object { $e = $_; ($m.Exports | Where-Object { $e.StartsWith($_) }).Count -gt 0 }
        if ($pub.Count -eq 0) { throw "$name 没有匹配导出前缀的符号" }
        $list = Join-Path $build "$name.pub.txt"
        Set-Content -Path $list -Value $pub -Encoding ascii
        $optd = Join-Path $build "$name.opt.ll"
        & $Opt -S "-passes=internalize,globaldce" "-internalize-public-api-file=$list" $ll -o $optd
        if ($LASTEXITCODE -ne 0) { throw "opt internalize/globaldce 失败 ($name)" }
        $ll = $optd
    }

    $obj = Join-Path $build "$name.obj"
    $optLevel = "O1"
    if ($m.Opt) { $optLevel = $m.Opt }
    $marchArgs = @()
    if ($m.March) { $marchArgs = @("-march=$($m.March)") }
    # 按函数/数据独立成段（COMDAT）：链接器 /OPT:REF 才能按符号回收归档成员内部
    # 未被引用的函数（如 tbl 成员里几十个未用到的扫描变体），避免拉入一个 tl_tbl$* 符号
    # 就把整份 tbl.obj 的全族函数全带进最终可执行文件。
    & $Clang "-$optLevel" @marchArgs -ffunction-sections -fdata-sections -c $ll -o $obj
    if ($LASTEXITCODE -ne 0) { throw "clang 编译 $name.obj 失败" }
    $objs += $obj
    $objNames += "$name.obj"
}

$outPath = Join-Path $root $Out
if (Test-Path $outPath) { Remove-Item $outPath -Force }
# 在 _rtbuild 内用相对成员名打包，避免归档成员名带绝对路径。
Push-Location $build
try {
    & $Lib /out:$outPath @objNames
    if ($LASTEXITCODE -ne 0) { throw "llvm-lib 打包失败" }
} finally {
    Pop-Location
}
Write-Host "[rt] 已生成 $outPath（$($objs.Count) 个成员）"

if (-not $Keep) {
    Remove-Item $build -Recurse -Force -ErrorAction SilentlyContinue
}
