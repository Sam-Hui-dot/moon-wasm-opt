# moon-wasm-opt

[![Live Browser Playground](https://img.shields.io/badge/Live%20Demo-GitHub%20Pages%20(Zero%20Upload)-047857?style=for-the-badge)](https://sam-hui-dot.github.io/moon-wasm-opt/)
[![CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml/badge.svg)](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml)
[![Mooncakes](https://img.shields.io/badge/mooncakes-Sam--Hui--dot%2Fmoon--wasm--opt%400.6.1-orange)](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt%400.6.1)

纯 MoonBit 实现的 **WebAssembly 2.0 与 WasmGC 二进制优化器、WAT 反汇编器、体积 Treemap 剖析器与零上传浏览器在线优化工作台**（零 C++ Binaryen 依赖）。

项目以**全目标纯 MoonBit 核心库**（`Sam-Hui-dot/moon-wasm-opt`，支持 `wasm` / `wasm-gc` / `js` / `native`）、**命令行工具**（`cmd/main`）与**零上传浏览器工作台**（`web/` + [GitHub Pages](https://sam-hui-dot.github.io/moon-wasm-opt/)）三形态交付。能够直接解析、优化并重编码真实 MoonBit 1.0 `--release` Linear Wasm 与 WasmGC 产物。验证覆盖 V8 和 `wasm-tools` 二进制验签、官方 WebAssembly Core / GC 套件，以及真实 fixture 的优化前后运行对拍。

## 与工具链内置 `~/.moon/bin/moon-wasm-opt` 的定位区分

MoonBit 官方工具链自带一个约 10 MB 的本地 C++ Binaryen 二进制（`~/.moon/bin/moon-wasm-opt`），用于本地构建链路的离线后处理。本仓库 `Sam-Hui-dot/moon-wasm-opt` 的定位与之互补，核心差异在于：

- **可编程纯 MoonBit 核心库（全目标）**：可直接 `moon add` 编译进 `wasm` / `wasm-gc` / `js` / `native` 业务程序、边缘 Worker、IDE 扩展或前端工具链，无需子进程调用本机 C++ 二进制；
- **内置可观测性与零上传工作台**：同一份纯 MoonBit 引擎提供二进制体积账单、SVG Treemap、17-Pass 减重瀑布图、符号化 WAT 反汇编与浏览器端零上传实时 `WebAssembly.validate()`；
- **执行速度与诚实边界**：`0.4.0` 通过位集合 `LocalBitSet` 活跃分析与脏标记按函数增量编码，在 GitHub Actions Ubuntu CI 上 4 份真实 MoonBit `--release` 产物耗时全面快于 Binaryen `v133`；剩余压缩率差距与演进路线详见 [docs/known-gaps.md](docs/known-gaps.md)。

## 核心能力（`0.6.1`）

- **完整的 Wasm 2.0 + WasmGC 无损二进制编解码器**（`types.mbt`, `leb128.mbt`, `decoder.mbt`, `encoder.mbt`）
  - 覆盖全部 13 个标准段（含 WasmGC `rec` / `sub` / `sub final` / `struct` / `array` / `func` 复合类型、`Tag`、`DataCount`、全部 8 种 `Element` 与 3 种 `Data` 段形态）与自定义段（含 `name` 符号表解析与同步重编码）；
  - 覆盖核心控制流、变量、表、内存、数值、引用、`0xFC` bulk-memory / 饱和转换、`0xFB` WasmGC（`struct.*` / `array.*` / `ref.test` / `ref.cast` / `br_on_cast` / `i31`）、`try_table` 异常处理与 `0xFD` SIMD 指令。
- **23 个编译优化 Pass 与 12 路脏标记增量收敛管线（`-O1` / `-O2` / `-Os` / `-Oz --converge`）**
  - **`0.6.1` 优化 Pass**：
    - `wasmgc-type-refine`（`opt_type_refine.mbt`）：全程序不可变结构体字段常量传播（`GUFA-Const`）、任意非尾部写后不读结构体字段安全重排裁剪、未逃逸内部函数非空形参收紧与块内非空流传播（消除冗余 `ref.as_non_null`/`ref.is_null`/`br_on_null`）；
    - `cse-v2`（`opt_cse_v2.mbt`）：单次使用纯局部下沉（`Local Sinking`）、块内小常数/局部拷贝转发，以及按精确 LEB128 字节收益门禁的多出现纯表达式/不可变 `struct.get`/大常数自动提炼（`Cost-Gated Hoisting`）；
    - `merge-similar` + `outline`（`opt_outline.mbt`）：后收敛相似函数参数化合并（同时支持 Linear Wasm `i32.const` 与 WasmGC 不可变 `global.get` 最多 3 槽位参数化合并为共享核心 + 极简 thunk）与重复冷 trap 序列外提。
  - **`0.5.0` 新增三大优化 Pass**：
    - `wasmgc-gufa`（`opt_wasmgc_gufa.mbt`）：全程序 WasmGC 结构体写后不读尾部字段裁剪与只读可变字段 `mut -> imm` 收紧；
    - `local-cse`（`opt_cse.mbt`）：基本块内零新增局部变量的 2/3 指令纯表达式公共子表达式复用与内存/字段读转发；
    - `cfg-merge`（`opt_cfg_merge.mbt`）：无分支 `block`/`loop` 拆壳、尾部冗余 `br 0` 消除、同型嵌套块合并与同构 `if/else` 折叠。
  - **高性能管线底座**：`LocalBitSet` 稠密位矩阵活跃分析与干涉图、按函数脏标记跳过空转 Pass、按变更函数增量计量字节并在收敛结束时仅执行 1 次全模块编码；
  1. `strip-custom`：按需剥离非执行自定义段（支持 `--keep-names` 保留并同步符号名）；
  2. `dedup-types`：严格遵循 WasmGC Iso-Recursive 类型等价规范的同构 `RecGroup` 去重与单元素 `rec` 包装清理；
  3. `const-globals`：模块内不可变标量/静态引用全局常量传播（显式禁止传播 WasmGC 堆构造初值以保持 `ref.eq` 语义）；
  4. `write-only-globals`（`0.4.0` 新增）：识别未导出且全模块零读取的可变全局变量，将 `global.set` 降级为 `drop` 并交由后续 `peephole` 与 `module-dce` 彻底清理；
  5. `dae`：严格内部函数的统一常量实参传播与尾死参数裁剪（支持 `--no-dae`）；
  6. `const-fold + peephole`：`i32`/`i64` 常量折叠、代数恒等化简、整数比较取反折叠（排除 `f32`/`f64` 保护 IEEE-754 `NaN` 语义）、`local.set + local.get -> local.tee` 融合、纯表达式（含 `v128.const`）`drop` 消除及常量控制流剪枝；
  7. `simd-opt`（`0.4.0` 新增）：Wasm SIMD `0xFD` 常量折叠与恒等化简（`v128.not`/`and`/`andnot`/`or`/`xor`、`i32x4`/`i64x2` `splat`/`extract_lane`/`add`/`sub`、恒等 `i8x16.shuffle` 消除）；
  8. `wasmgc-opt`：WasmGC 验证器安全的静态冗余 `ref.cast`/`ref.cast_null`/`ref.as_non_null` 消除、`ref.func + call_ref -> call` 去虚化、`ref.is_null`/`ref.test` 与 `i31` 常量折叠；
  9. `simplify-cfg`：`i32.eqz + if` 条件反转、`if -> br_if` 规约、提前终止分支的 `else` 展平、`br_table` 尾部默认项裁剪与冗余嵌套空 `block` 合并；
  10. `code-folding`（`0.4.0` 新增）：纯条件 `If -> Select` 规约、布尔结果折叠、空类型 `If` 公共尾 `local.set`/`global.set` 提拉及单值 `If` 公共安全一元/常量二元尾算术提拉；
  11. `dce-instr`：消除 `nop`、`unreachable`/`return`/`br` 后的不可达死代码以及无分支目标的冗余 `block`/`loop`；
  12. `local-dse`：基于 `LocalBitSet` 的精确结构化后向活跃分析（含 `loop` 不动点与 `try_table` 异常路径保活）、死存储消除与直行基本块复制传播；
  13. `coalesce-locals`：稠密位矩阵干涉图 + 复制亲和贪心图着色局部槽位合并（保护入口活跃零初始化局部、安全复用死亡参数槽位，支持 `--no-coalesce`）；
  14. `local-opt`：移除未使用局部变量声明、按引用频次优先分配 1 字节 LEB128 槽位并按类型合并 `LocalGroup`；
  15. `module-dce`：从 `export` / `start` / `element` 根集出发做全模块调用图可达性垃圾回收，安全清理不可达函数、全局变量与未引用 `RecGroup`；
  16. `merge-funcs (ICF)`：基于规范化自调用指令体做精确同构函数合并并多轮收敛重定向全部调用点与表项；
  17. `inline` + `opt-data`：精确字节成本门禁函数内联（支持 `--no-inline`）及主动 Data 段前导/尾随零裁剪与长零洞拆分。

## 实测验证结果

### 1. 真实 MoonBit Wasm / WasmGC 三档基准

2026-12-05 在 Windows x64（Intel Core Ultra 9 275HX）使用 Moon 0.1.20261126 的 native release CLI 与 Binaryen v133 同机运行。每组先预热 1 次，再取 5 次 CLI 总耗时的中位数，包含进程启动、读入、优化及输出。MoonBit 使用各档默认配置，`-O1` 单轮，`-O2` / `-Oz` 默认收敛。Binaryen 使用 `--all-features --disable-custom-descriptors --disable-compact-imports`，关闭两项实验性编码以兼容 Node.js 24.14.1 V8 和 `wasm-tools 1.227.1`。测量产物均通过这两套验签。脚本将每轮耗时写入 `demo/out/benchmark.json`。[复现脚本](demo/benchmark.py)

| Fixture（原始 B / 定义函数数） | 档位 | MoonBit 输出 B（缩减） | 定义函数变化 | 中位 ms | Binaryen 输出 B（缩减） | 定义函数变化 | 中位 ms |
|---|---|---:|---:|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm`（10,285 / 94） | `-O1` | 9,751（5.19%） | 94→94 | 16.6 | 8,509（17.27%） | 94→86 | 24.0 |
| | `-O2` | 8,487（17.48%） | 94→45 | 44.1 | 7,106（30.91%） | 94→43 | 58.0 |
| | `-Oz` | 8,318（19.12%） | 94→63 | 48.3 | 6,928（32.64%） | 94→43 | 67.5 |
| `moonbit-kernel-wasmgc.wasm`（5,988 / 60） | `-O1` | 5,909（1.32%） | 60→60 | 15.3 | 5,667（5.36%） | 60→58 | 18.7 |
| | `-O2` | 5,359（10.50%） | 60→33 | 25.9 | 4,282（28.49%） | 60→26 | 39.0 |
| | `-Oz` | 4,934（17.60%） | 60→44 | 25.4 | 4,180（30.19%） | 60→26 | 43.2 |
| `moonbit-self-cli-wasm.wasm`（419,023 / 1,446） | `-O1` | 378,072（9.77%） | 1,446→1,446 | 173.1 | 339,214（19.05%） | 1,446→1,300 | 223.9 |
| | `-O2` | 375,958（10.28%） | 1,446→942 | 1,171.5 | 314,985（24.83%） | 1,446→668 | 600.5 |
| | `-Oz` | 320,298（23.56%） | 1,446→936 | 1,665.5 | 287,204（31.46%） | 1,446→691 | 774.0 |
| `moonbit-self-lib-wasmgc.wasm`（204,727 / 857） | `-O1` | 195,816（4.35%） | 857→857 | 78.4 | 174,119（14.95%） | 857→815 | 115.6 |
| | `-O2` | 202,672（1.00%） | 857→620 | 271.6 | 154,365（24.60%） | 857→319 | 435.5 |
| | `-Oz` | 166,910（18.47%） | 857→596 | 1,139.0 | 150,256（26.61%） | 857→316 | 557.2 |

在 `-Oz --converge` 运行对拍中，每份内核执行 32 次调用并检查 NaN 和导出函数身份，WasmGC 自举 fixture 的 5 个种子校验和全部一致。WASI CLI 的 5 项对拍覆盖帮助、未知命令、`inspect`、`roundtrip`、`opt`，比较退出码、stdout、stderr 和生成的 Wasm。该 fixture 需要 `moonbitlang/async` 与 `__moonbit_fs_unstable` 宿主导入，本机使用 `moonrun` 完成验证。[真实 fixture 验证脚本](demo/verify_oracle.py)

### 2. 官方 WebAssembly Core / GC 规范回归

在 WebAssembly/spec 快照 `4be0857b2e017869ed4c1e7e834a08bdada5caf8` 上自动发现并处理了 **114/114 套**。`wasm-tools 1.227.1` 验签了 1,421 个模块的回编和 `-Oz --converge` 产物，Node.js 24.14.1 的 V8 验签了其中 1,420 个。V8 对拍得到 **17,078 条返回、709 条 trap、150 条链接失败**一致，另有 26 项模块或动作检查受工具链与 JS 宿主限制跳过。规范样本总体积由 219,527 B 降至 178,326 B（18.77%）。[验证脚本](demo/verify_spec.py)

| 此前跳过的套件 | 本次覆盖 | 工具限制 |
|---|---|---|
| `core/align.wast` | 25 个模块、47 条返回、1 条 trap，解码器拒绝 2 个保留位非法的 memarg 二进制 | `json-from-wast` 无法为两条含 `u64::MAX` 偏移的 memory32 `assert_invalid` 生成输入（第 1004、1016 行） |
| `core/annotations.wast` | 10 个模块、65 条畸形 WAT 拒绝检查 | 引用 WAT 先由 `wasm-tools parse` 处理 |
| `core/comments.wast` | 7 个模块、5 条返回、5 条畸形 WAT 拒绝检查 | 引用 WAT 先由 `wasm-tools parse` 处理 |
| `core/utf8-invalid-encoding.wast` | 3 个模块、182 条畸形 WAT 拒绝检查 | `wasm-tools parse` 接受 Unicode 转义内的连续下划线（第 211 行） |
| `gc/type-subtyping.wast` | 54 个模块、17 条返回、12 条 trap、8 条链接失败 | `json-from-wast` 无法表示一条含两个直接父类型的 `assert_invalid`（第 1003 行） |

对拍比较同一宿主中的优化前后结果与 trap，引用结果按 JS 可观察类别比较。通用 `assert_invalid`、栈耗尽和异常断言仍在测试框架的覆盖范围之外。

## 快速使用

### 1. 作为 MoonBit 核心库导入（支持 Wasm / WasmGC / JS / Native）

```powershell
moon add Sam-Hui-dot/moon-wasm-opt@0.4.0
```

```moonbit
let (opt_bytes, report) = @moon-wasm-opt.optimize_bytes(
  raw_wasm_bytes,
  config=@moon-wasm-opt.opt_config(level=Oz, converge=true),
)
let treemap_svg = @moon-wasm-opt.render_treemap_svg(@moon-wasm-opt.analyze_module(opt_bytes))
let waterfall_svg = @moon-wasm-opt.render_opt_waterfall_svg(report)
```

### 2. CLI 命令

```powershell
# 执行 17-Pass -Oz --converge 优化并输出逐 Pass 减重报告
moon run --target native cmd/main -- opt demo/fixtures/moonbit-self-cli-wasm.wasm --out demo/out/self.opt.wasm -Oz --converge

# 可选诊断开关：关闭内联、图着色局部合并或死参数裁剪
moon run --target native cmd/main -- opt demo/fixtures/moonbit-kernel-wasm.wasm --out demo/out/kernel.opt.wasm -Oz --no-inline --no-coalesce --no-dae

# 查看模块体积账单或导出原生 SVG 体积 Treemap
moon run --target native cmd/main -- inspect demo/fixtures/moonbit-self-lib-wasmgc.wasm --format svg --out demo/out/treemap.svg

# 反汇编指定函数为可读 WAT
moon run --target native cmd/main -- disasm demo/fixtures/moonbit-kernel-wasm.wasm --func fib

# 对比两个 .wasm 的体积与函数变化
moon run --target native cmd/main -- diff demo/fixtures/moonbit-kernel-wasm.wasm demo/out/opt-moonbit-kernel-wasm.wasm --format md
```

### 3. 本地测试与对拍

```powershell
# 格式检查与四目标检查、单元测试
moon fmt --check
moon check --target wasm --deny-warn
moon check --target wasm-gc --deny-warn
moon check --target js --deny-warn
moon check --target native --deny-warn
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon test --target native --deny-warn

# 构建零上传浏览器工作台并跑 V8 冒烟
python demo/build_web.py

# 构建供验证脚本和基准复用的 native release CLI
moon build --target native --release --deny-warn cmd/main

# 验签并对拍内核、WasmGC 自举执行和 WASI CLI
python demo/verify_oracle.py

# 如本机已安装 wasm-tools，可运行官方 WebAssembly/spec 全量自动发现回归
python demo/verify_spec.py --spec-dir /path/to/WebAssembly/spec

# 复现本机三档基准，wasm-opt 在 PATH 中时加入 Binaryen
python demo/benchmark.py --repeat 5
```

## License & Third-Party Notices

- Project license: [Apache-2.0](LICENSE)
- Upstream & compiled artifact notices (`moonbitlang/core` Apache-2.0 §4(d) & embedded Go/V8/fdlibm/musl/FreeBSD/Zlib notices for `demo/fixtures/*.wasm` and `docs/moon-wasm-opt.js`): see [NOTICE](NOTICE), [demo/fixtures/NOTICE](demo/fixtures/NOTICE), [docs/NOTICE](docs/NOTICE), and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
