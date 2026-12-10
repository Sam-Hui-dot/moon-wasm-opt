# moon-wasm-opt

[![Live Browser Playground](https://img.shields.io/badge/Live%20Demo-GitHub%20Pages%20(Zero%20Upload)-047857?style=for-the-badge)](https://sam-hui-dot.github.io/moon-wasm-opt/)
[![CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml/badge.svg)](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml)
[![Mooncakes](https://img.shields.io/badge/mooncakes-Sam--Hui--dot%2Fmoon--wasm--opt%400.6.1-orange)](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt%400.6.1)

纯 MoonBit 实现的 **WebAssembly 2.0 与 WasmGC 二进制优化器、静态规范验证器、WAT 汇编器与反汇编器、体积 Treemap 剖析器与零上传浏览器工作台**（零 C++ Binaryen 依赖）。

项目以**全目标纯 MoonBit 核心库**（`Sam-Hui-dot/moon-wasm-opt`，支持 `wasm` / `wasm-gc` / `js` / `native`）、**命令行工具**（`cmd/main`）与**零上传浏览器工作台**（`web/` + [GitHub Pages](https://sam-hui-dot.github.io/moon-wasm-opt/)）三形态交付。能够直接解析、优化并重编码真实 MoonBit 1.0 `--release` Linear Wasm 与 WasmGC 产物。验证覆盖 V8 和 `wasm-tools` 二进制验签、官方 WebAssembly Core / GC 套件，以及真实 fixture 的优化前后运行对拍。

## 与工具链内置 `~/.moon/bin/moon-wasm-opt` 的定位区分

MoonBit 官方工具链自带一个约 10 MB 的本地 C++ Binaryen 二进制（`~/.moon/bin/moon-wasm-opt`），用于本地构建链路的离线后处理。本仓库 `Sam-Hui-dot/moon-wasm-opt` 的定位与之互补，核心差异在于：

- **可编程纯 MoonBit 核心库（全目标）**：可直接 `moon add` 编译进 `wasm` / `wasm-gc` / `js` / `native` 业务程序、边缘 Worker、IDE 扩展或前端工具链，无需子进程调用本机 C++ 二进制；
- **内置可观测性与零上传工作台**提供二进制体积账单、SVG Treemap、逐 Pass 减重瀑布图、WAT 编辑、即时汇编和完整模块反汇编，并列显示纯 MoonBit 与浏览器 `WebAssembly.validate()` 的结果。
- **同机对照**涵盖端到端耗时、压缩率和运行行为。不同档位和模块的耗时各有优势，实测数据见下方。剩余压缩差距与演进路线见 [已知差距](docs/known-gaps.md)。

## 核心能力（`0.6.1`）

- **完整的 Wasm 2.0 + WasmGC 无损二进制编解码器**（`types.mbt`, `leb128.mbt`, `decoder.mbt`, `encoder.mbt`）
  - 覆盖全部 13 个标准段（含 WasmGC `rec` / `sub` / `sub final` / `struct` / `array` / `func` 复合类型、`Tag`、`DataCount`、全部 8 种 `Element` 与 3 种 `Data` 段形态）与自定义段（含 `name` 符号表解析与同步重编码）；
  - 覆盖核心控制流、变量、表、内存、数值、引用、`0xFC` bulk-memory / 饱和转换、`0xFB` WasmGC（`struct.*` / `array.*` / `ref.test` / `ref.cast` / `br_on_cast` / `i31`）、`try_table` 异常处理与 `0xFD` SIMD 指令。
- **纯 MoonBit 静态规范验证器**检查段顺序与索引、常量表达式、iso-recursive 类型等价和子类型、多态操作数栈、非空局部变量初始化与多值控制流。支持 WasmGC、核心 SIMD 与 relaxed SIMD、`try_table`、tail call、bulk memory、memory64 和 multi-memory。函数体诊断带函数索引和二进制字节偏移。
- **双向 WAT 工具链**在 MoonBit 中解析文本、解析符号并构造同一套模块 AST。支持折叠与线性指令混写、内联导入导出及段缩写、WasmGC、批量内存、SIMD 和异常处理。浮点字面量按目标宽度精确舍入，打印保留 NaN 载荷、符号零和向量立即数。语法诊断返回 1 起始的行号和列号。
- **29 个可报告的 Pass 与 12 路按函数追踪的增量管线**（`-O1` / `-O2` / `-Os` / `-Oz`）。各档选择不同的 Pass。
  - **全程序与表达式优化**
    - `wasmgc-type-refine`（`opt_type_refine.mbt`）：全程序不可变结构体字段常量传播（`GUFA-Const`）、任意非尾部写后不读结构体字段安全重排裁剪、未逃逸内部函数非空形参收紧与块内非空流传播（消除冗余 `ref.as_non_null`/`ref.is_null`/`br_on_null`）；
    - `wasmgc-struct-inference`（`opt_gc_struct_inference.mbt`）汇总私有结构体的构造点，收紧不可变引用字段。具有单一目标的闭包可改为直接调用，包括无写入的私有可变字段和封闭递归组。改写保留接收者求值和空引用 trap。
    - `cse-v2`（`opt_cse_v2.mbt`）：单次使用纯局部下沉（`Local Sinking`）、块内小常数/局部拷贝转发，以及按精确 LEB128 字节收益门禁的多出现纯表达式/不可变 `struct.get`/大常数自动提炼（`Cost-Gated Hoisting`）；
    - `merge-similar` + `outline`（`opt_outline.mbt`）在收敛后合并相似函数。支持最多 6 个不同的数值字面量或不可变全局读取，保留可观察的函数身份，单次直接调用可绕过 thunk。重复 trap 序列使用线性扫描寻找可外提的闭合后缀。
  - **结构体、局部表达式与控制流**
    - `wasmgc-gufa`（`opt_wasmgc_gufa.mbt`）：全程序 WasmGC 结构体写后不读尾部字段裁剪与只读可变字段 `mut -> imm` 收紧；
    - `wasmgc-local-subtyping`（`opt_local_subtyping.mbt`）验证结构化控制流中的局部变量初始化和全部写入，收紧非空引用槽位，消除随后的冗余空检查与转换。
    - `local-cse`（`opt_cse.mbt`）：基本块内零新增局部变量的 2/3 指令纯表达式公共子表达式复用与内存/字段读转发；
    - `cfg-merge`（`opt_cfg_merge.mbt`）：无分支 `block`/`loop` 拆壳、尾部冗余 `br 0` 消除、同型嵌套块合并与同构 `if/else` 折叠。
  - **增量计量**使用 `LocalBitSet` 做活跃分析与干涉图构建。函数级脏标记跳过已收敛的分析，计量器直接累计编码长度。
  1. `strip-custom`：按需剥离非执行自定义段（支持 `--keep-names` 保留并同步符号名）；
  2. `dedup-types`：严格遵循 WasmGC Iso-Recursive 类型等价规范的同构 `RecGroup` 去重与单元素 `rec` 包装清理；
  3. `const-globals`：模块内不可变标量/静态引用全局常量传播（显式禁止传播 WasmGC 堆构造初值以保持 `ref.eq` 语义）；
  4. `write-only-globals` 将未导出且全模块零读取的可变全局变量写入降为 `drop`，供后续清理。
  5. `dae` 对直接调用的内部函数裁剪任意位置的死参数，传播统一数值实参，裁剪所有调用点都丢弃的返回值。调用点保留有副作用或可能 trap 的实参求值，支持 `--no-dae`。
  6. `const-fold + peephole` 折叠整数常量和整数比较，融合局部读写、清理纯值和常量控制流，并下沉可消除的块结果 `drop`。相同目标的连续条件与无条件分支可合并。
  7. `simd-opt` 折叠常见 `0xFD` 常量表达式，并化简恒等置换。
  8. `wasmgc-opt`：WasmGC 验证器安全的静态冗余 `ref.cast`/`ref.cast_null`/`ref.as_non_null` 消除、`ref.func + call_ref -> call` 去虚化、`ref.is_null`/`ref.test` 与 `i31` 常量折叠；
  9. `simplify-cfg`：`i32.eqz + if` 条件反转、`if -> br_if` 规约、提前终止分支的 `else` 展平、`br_table` 尾部默认项裁剪与冗余嵌套空 `block` 合并；
  10. `code-folding` 折叠纯条件分支，并提取可安全复用的公共尾指令。
  11. `dce-instr`：消除 `nop`、`unreachable`/`return`/`br` 后的不可达死代码以及无分支目标的冗余 `block`/`loop`；
  12. `local-dse`：基于 `LocalBitSet` 的精确结构化后向活跃分析（含 `loop` 不动点与 `try_table` 异常路径保活）、死存储消除与直行基本块复制传播；
  13. `coalesce-locals`：稠密位矩阵干涉图 + 复制亲和贪心图着色局部槽位合并（保护入口活跃零初始化局部、安全复用死亡参数槽位，支持 `--no-coalesce`）；
  14. `local-opt`：移除未使用局部变量声明、按引用频次优先分配 1 字节 LEB128 槽位并按类型合并 `LocalGroup`；
  15. `module-dce` 使用工作队列追踪函数和全局可达性，清理未引用的 `RecGroup` 和声明式元素中的失效引用，保留仍在使用的 `ref.func` 声明。
  16. `merge-funcs (ICF)`：基于规范化自调用指令体做精确同构函数合并并多轮收敛重定向全部调用点与表项；
  17. `inline` 按被调用方优先的顺序处理调用，使用调用图强连通分量排除递归边，再计算函数体长度前缀、局部声明、参数绑定和可回收函数条目的字节成本。支持多参数栈转发、多值栈展开与 `--no-inline`。
  18. `opt-data` 裁剪主动 Data 段首尾的零字节，并拆分较长的零区间。
  19. `pack-func-indices` 按引用频次分配较短的函数索引，重写调用和引用，按全模块字节收益接受变更。
  20. `pack-type-indices` 在尺寸档按使用频度前移 WasmGC 类型，保持递归组完整和类型依赖顺序，只接受实际编码更小的模块。

## 实测验证结果

### 1. 真实 MoonBit Wasm / WasmGC 三档基准

Sprint W4 使用同一台 Windows x64（Intel Core Ultra 9 275HX）与 Moon 0.1.20261126 构建 `7d244da` 和 W4 的 native release CLI。各组预热 1 次，表中耗时是 5 次端到端 CLI 运行的中位数，包含启动、读入、优化与写出。函数数为定义函数数。Binaryen v133 使用 `--all-features --disable-custom-descriptors --disable-compact-imports`。所有输出通过纯 MoonBit 验证器、Node.js 24.14.1 V8 和 `wasm-tools 1.264.0`。三方对照的原始测量在 `demo/out/corpus/results.json`，单独的核心基准在 `demo/out/benchmark.json`。 [语料脚本](demo/verify_corpus.py) [核心基准脚本](demo/benchmark.py)

| 产物（原始 B / 定义函数） | 档位 | 7d244da B / 函数 / ms | W4 B / 函数 / ms | Binaryen v133 B / 函数 / ms |
|---|---|---:|---:|---:|
| `moonbit-kernel-wasm.wasm`（10,285 / 94） | `-O1` | 9,733 / 94 / 13.51 | 9,733 / 94 / 13.25 | 8,509 / 86 / 19.10 |
|  | `-O2` | 8,283 / 60 / 27.11 | 8,182 / 59 / 27.06 | 7,106 / 43 / 49.86 |
|  | `-Oz` | 8,285 / 61 / 34.90 | 8,125 / 55 / 28.98 | 6,928 / 43 / 55.37 |
| `moonbit-kernel-wasmgc.wasm`（5,988 / 60） | `-O1` | 5,906 / 60 / 12.29 | 5,906 / 60 / 11.90 | 5,667 / 58 / 17.14 |
|  | `-O2` | 4,960 / 45 / 18.46 | 4,665 / 38 / 18.66 | 4,282 / 26 / 36.58 |
|  | `-Oz` | 4,960 / 45 / 19.77 | 4,665 / 38 / 19.60 | 4,180 / 26 / 40.31 |
| `moonbit-self-cli-wasm.wasm`（419,023 / 1,446） | `-O1` | 377,937 / 1,446 / 112.79 | 377,915 / 1,446 / 107.50 | 339,214 / 1,300 / 199.94 |
|  | `-O2` | 337,298 / 1,019 / 486.95 | 334,169 / 974 / 469.01 | 314,985 / 668 / 544.99 |
|  | `-Oz` | 317,485 / 960 / 921.74 | 315,519 / 876 / 878.77 | 287,204 / 691 / 701.89 |
| `moonbit-self-lib-wasmgc.wasm`（204,727 / 857） | `-O1` | 195,750 / 857 / 58.07 | 195,750 / 857 / 54.72 | 174,119 / 815 / 106.21 |
|  | `-O2` | 170,210 / 654 / 239.79 | 164,847 / 531 / 272.47 | 154,365 / 319 / 401.26 |
|  | `-Oz` | 164,618 / 613 / 711.66 | 158,887 / 490 / 611.82 | 150,256 / 316 / 515.69 |

在 `-Oz --converge` 运行对拍中，每份内核执行 32 次调用并检查 NaN 和导出函数身份，WasmGC 自举 fixture 的 5 个种子校验和全部一致。WASI CLI 的 5 项对拍覆盖帮助、未知命令、`inspect`、`roundtrip`、`opt`，比较退出码、stdout、stderr 和生成的 Wasm。该 fixture 需要 `moonbitlang/async` 与 `__moonbit_fs_unstable` 宿主导入，本机使用 `moonrun` 完成验证。[真实 fixture 验证脚本](demo/verify_oracle.py)

W4 运行探针在 V8 中检查闭包调用、空接收者 trap、`ref.eq` 对象身份、实参副作用、丢弃多返回值和 `try_table` 捕获载荷。wasm、wasm-gc、js、native 四个目标各通过 80 项测试。浏览器包通过四份核心样本的 Node V8 冒烟。 [运行探针](demo/w4-semantics.wat)

### 2. 跨仓 MoonBit 生态语料

`verify_corpus.py` 在临时镜像中编译 `moon-tla`、`moon-zk`、`moon-pprof` 的 release 线性 CLI 和 WasmGC 库探针。下表的六份产物与上一节四份核心 fixture 共十份。三套优化器在每档使用相同的原始字节。`moon-tla` 包含该仓库当时的工作区修改，源码与二进制散列随语料报告记录。

| 产物（原始 B / 定义函数） | 档位 | 7d244da B / 函数 / ms | W4 B / 函数 / ms | Binaryen v133 B / 函数 / ms |
|---|---|---:|---:|---:|
| `moon-pprof-wasm.wasm`（639,246 / 1,847） | `-O1` | 578,503 / 1,847 / 171.69 | 577,885 / 1,847 / 169.39 | 521,731 / 1,654 / 269.44 |
|  | `-O2` | 514,549 / 1,336 / 785.82 | 510,528 / 1,271 / 662.26 | 478,382 / 857 / 954.82 |
|  | `-Oz` | 489,088 / 1,263 / 1495.21 | 487,127 / 1,154 / 1414.51 | 443,862 / 883 / 1121.90 |
| `moon-pprof-wasm-gc.wasm`（183,640 / 794） | `-O1` | 177,432 / 794 / 53.53 | 177,432 / 794 / 51.93 | 164,492 / 758 / 108.49 |
|  | `-O2` | 163,692 / 622 / 241.72 | 160,006 / 515 / 242.62 | 149,127 / 324 / 848.71 |
|  | `-Oz` | 161,643 / 614 / 598.71 | 156,190 / 487 / 560.43 | 144,477 / 321 / 1241.16 |
| `moon-tla-wasm.wasm`（730,666 / 1,817） | `-O1` | 662,707 / 1,817 / 187.80 | 662,684 / 1,817 / 186.37 | 612,080 / 1,634 / 391.95 |
|  | `-O2` | 587,250 / 1,372 / 901.94 | 584,230 / 1,313 / 857.16 | 563,728 / 928 / 1156.70 |
|  | `-Oz` | 560,163 / 1,304 / 1654.34 | 558,578 / 1,200 / 1663.79 | 525,272 / 954 / 1643.66 |
| `moon-tla-wasm-gc.wasm`（326,414 / 1,296） | `-O1` | 313,554 / 1,296 / 92.93 | 313,554 / 1,296 / 91.68 | 279,861 / 1,213 / 176.67 |
|  | `-O2` | 279,504 / 1,034 / 450.01 | 271,753 / 829 / 460.64 | 253,041 / 553 / 771.11 |
|  | `-Oz` | 270,634 / 968 / 1497.21 | 259,591 / 773 / 1139.45 | 246,536 / 552 / 1230.00 |
| `moon-zk-wasm.wasm`（513,246 / 1,572） | `-O1` | 463,196 / 1,572 / 120.23 | 462,581 / 1,572 / 125.62 | 425,298 / 1,449 / 238.09 |
|  | `-O2` | 407,134 / 1,185 / 801.23 | 404,351 / 1,119 / 714.52 | 395,185 / 846 / 693.38 |
|  | `-Oz` | 394,722 / 1,170 / 1191.62 | 391,805 / 1,076 / 1300.33 | 363,647 / 877 / 842.99 |
| `moon-zk-wasm-gc.wasm`（19,656 / 174） | `-O1` | 19,135 / 174 / 16.54 | 19,135 / 174 / 16.98 | 17,781 / 170 / 25.25 |
|  | `-O2` | 16,649 / 124 / 44.18 | 15,795 / 99 / 38.14 | 14,935 / 68 / 94.25 |
|  | `-Oz` | 16,654 / 125 / 46.52 | 15,736 / 97 / 46.73 | 14,660 / 68 / 121.81 |

90 个优化结果全部通过三重验签。基线和 W4 各有 30 个结果通过运行对拍。Binaryen 的 30 个结果中有 24 个完全通过，两份核心内核在三档各有一个可观察的导出函数身份差异。样本覆盖 TLA+ 表达式与模型检查、ZK 电路与证明校验、pprof 压缩格式解码与统计。 [W4 差距剖析](docs/known-gaps.md#sprint-w4-gap-attribution)

### 3. 官方 WebAssembly 规范对拍

静态门禁在 WebAssembly/spec 快照 `4be0857b2e017869ed4c1e7e834a08bdada5caf8` 上递归发现 `test/` 下全部 **266 套 WAST**，逐条比较 native MoonBit CLI 和 `wasm-tools 1.264.0` 的接受／拒绝结果。 [规范快照](https://github.com/WebAssembly/spec/tree/4be0857b2e017869ed4c1e7e834a08bdada5caf8/test) [对拍脚本](demo/verify_validate.py)

| 可交给二进制验证器的用例 | MoonBit 与 wasm-tools 一致 |
|---|---:|
| 合法模块通过 | 2,555 |
| `assert_invalid` 拒绝 | 2,764 |
| `assert_malformed` 拒绝 | 712 |
| 拒绝合计 | 3,476 |
| 两个二进制验证器判定差异 | 0 |

另有 1,287 条畸形引用 WAT 在转换阶段被拒，无法交给二进制验证器。四条畸形文本被 `wasm-tools` 转成了有效二进制，分别是 `core/imports.wast` 第 744、748、752 行的 tag 后置 import 和 `core/utf8-invalid-encoding.wast` 第 211 行的 Unicode 转义连续下划线。旧式异常的 12 个用例无法转换，包括 5 个正例和 7 个 `assert_invalid`。源文件里的 2,771 条 `assert_invalid` 和 2,003 条 `assert_malformed` 均有记录。所有结果、源码行号和跳过原因写入 `demo/out/validate-spec-results.json`。CI 对未列入已核对例外的转换失败、验证器崩溃和结果差异报错。

优化器运行回归覆盖其中 **114/114 套**。`wasm-tools 1.264.0` 验证了 1,422 个模块的回编和 `-Oz --converge` 产物，纯 MoonBit 验证器也通过了这 1,422 个优化产物。Node.js 24.14.1 的 V8 验证了其中 1,421 个。优化前后对拍有 **17,093 条返回、709 条 trap、150 条链接失败**一致，另有 9 项模块或动作检查受 JS 宿主限制跳过。总大小由 219,924 B 降至 177,383 B（减小 19.34%）。运行回归按 JS 可观察类别比较引用结果，官方脚本的覆盖范围之外还有栈耗尽和通用异常载荷断言。 [验证脚本](demo/verify_spec.py)

### 4. 官方 WAT 双向对拍

使用同一规范快照和 `wasm-tools 1.264.0`，`verify_wat.py` 扫描 **266/266 套 WAST**。任何未登记的转换失败、拒绝差异或运行不一致都会使门禁失败。 [WAT 对拍脚本](demo/verify_wat.py)

| 路径 | 通过数 | V8 执行抽样 |
|---|---:|---|
| A · 二进制 → WAT → 二进制 | **2,555** | 117 个模块，3,121 条返回、84 条 trap 一致 |
| B · 官方原始 WAT 直解 | **2,453** | 98 个模块，3,121 条返回、84 条 trap 一致 |
| C · 畸形文本 `assert_malformed` | **1,291 / 1,291 拒绝** | 全部返回带行列号的错误，零崩溃 |

路径 A 的输出文本也通过 `wasm-tools parse`。旧式异常有 5 个正例和 7 个负例无法由参考工具转换，其中 5 个正例也计为路径 B 的跳过。B 的 V8 样本少 19 个 `core/elem.wast` 的嵌入式二进制，它们已在路径 A 运行。参考工具对 `core/names.wast` 第 19 行的原始 Unicode 文本启用了更严格的限制，该条使用同一官方输入由 `json-from-wast` 生成的二进制作基准，MoonBit 仍直接解析原文。另有 19 条自定义注解专用断言单列。逐条记录写入 `demo/out/wat-spec-results.json`。

### 5. 固定种子属性回归与浏览器验收

属性脚本默认从 0 到 4,999 取连续种子，每个 profile 分得 1,250 个模块。Node.js 为每个版本创建一个实例并连续调用 `run(i32)` 16 次，含正负边界和重复输入。原始模块、四档优化产物和抽样 WAT 往返产物均接受 MoonBit、`wasm-tools` 和 Node.js V8 三重校验。运行对拍逐项比较 JS 可观察返回值和 trap 消息。结果写入 `demo/out/property-results.json`。 [属性回归脚本](demo/verify_property.py)

| Profile | 种子区间（含端点） | 原始模块 | WAT 往返 |
|---|---:|---:|---:|
| `core` | 0–1,249 | 1,250 | 125 |
| `multivalue` | 1,250–2,499 | 1,250 | 125 |
| `gc` | 2,500–3,749 | 1,250 | 125 |
| `simd` | 3,750–4,999 | 1,250 | 125 |

使用 `wasm-tools 1.264.0` 和 Node.js 24.14.1，三重校验通过 **25,500** 份二进制，包括 5,000 份原始模块、20,000 份优化产物和 500 份 WAT 往返产物。四档优化共 **320,000** 次调用比较（299,768 次返回、20,232 次 trap），WAT 往返另有 **8,000** 次比较（7,435 次返回、565 次 trap）。两条路径的运行差异均为 0，优化 Pass、WAT 打印与解析、二进制验证器的修复记录和复现种子均为空。

Playwright 通过本地 HTTP 服务验收工作台。无头 Edge 158.0.4370.61 和 Chrome 158.0.8127.89 均通过四个内置 Wasm/WasmGC 示例的双验证、体积账单、Treemap 和瀑布图检查。编辑合法 WAT 自动更新优化结果，畸形 WAT 显示第 2 行第 9 列。页面声明内联 favicon，修正了初次巡检发现的 `/favicon.ico` 404。两个浏览器均为 0 console error、0 warning 和 0 page error。 [浏览器巡检脚本](demo/playground_browser.js)

## 快速使用

### 1. 作为 MoonBit 核心库导入（支持 Wasm / WasmGC / JS / Native）

```powershell
moon add Sam-Hui-dot/moon-wasm-opt@0.6.1
```

```moonbit
@moon-wasm-opt.validate_bytes(raw_wasm_bytes)
let (opt_bytes, report) = @moon-wasm-opt.optimize_bytes(
  raw_wasm_bytes,
  config=@moon-wasm-opt.opt_config(level=Oz, converge=true),
)
let treemap_svg = @moon-wasm-opt.render_treemap_svg(@moon-wasm-opt.analyze_module(opt_bytes))
let waterfall_svg = @moon-wasm-opt.render_opt_waterfall_svg(report)
```

两个验证 API 成功时返回 `Unit`，失败时抛出 `WasmError`。已有 `WasmModule` 时可调用 `validate_module(mod)`。这里的验证接口适用于本仓库当前源码。二进制编码与段顺序通过 `validate_bytes(bytes)` 检查。

WAT API 提供 `parse_wat_module(source)`、`parse_wat_module_bytes(utf8)`、`wat_to_wasm(source)`、`print_wat_module(mod)` 和 `wasm_to_wat(bytes)`。解析失败抛出 `WatError::WatSyntax(line, column, message)`。可组合 `validate_module` 或 `validate_bytes` 做静态规范校验，再将模块交给优化器。

测试模块构造器接受显式 `UInt64` 种子和 `smith_config`。相同配置和种子生成相同的模块与字节，调用 `generate_test_module(seed, config~)` 可直接取得 AST，调用 `generate_test_wasm_bytes(seed, config~)` 可取得编码后的二进制。支持 `Core`、`Multivalue`、`Gc`、`Simd`。函数数上限包含导出的 `run(i32)`（1–64），嵌套深度上限为 0–16。辅助函数按索引降序调用，循环使用 1–8 次的独立计数器，每次调用都会初始化计算用的私有全局变量。部分种子和输入会触发整数除零 trap。

### 2. CLI 命令

```powershell
# 汇编 WAT，并在写出前验证二进制
moon run --target native cmd/main -- parse input.wat --out demo/out/input.wasm --validate

# 输出可重新汇编的完整模块
moon run --target native cmd/main -- print demo/out/input.wasm --out demo/out/input.wat

# 静态验证单个模块，输出 JSON 诊断
moon run --target native cmd/main -- validate demo/fixtures/moonbit-kernel-wasmgc.wasm --format json

# 用连续种子 2500–2515 生成 WasmGC 测试模块，文件名为十进制种子
moon run --target native cmd/main -- synth --seed 2500 --count 16 --profile gc --max-functions 8 --max-depth 4 --out-dir demo/out/synth

# 执行 -Oz --converge 优化并输出逐 Pass 减重报告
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

`validate` 默认输出文本。`--format json` 返回 `ok`、`file` 和 `error`。接受返回退出码 `0`，拒绝或读取失败返回 `1`。浏览器工作台在本地并列验证输入和优化后的输出，并展示 MoonBit 诊断。

工作台的 **WAT editor** 在输入停顿后自动汇编和校验，校验通过即更新优化结果。**Assemble and Optimize** 可立即执行同一流程，**Edit Optimized WAT** 可将完整优化后模块载入编辑器。语法错误会标出行列号，工作台保留上一次成功的优化结果。

### 3. 本地测试与对拍

```powershell
# 格式检查与四目标检查、单元测试
moon fmt --check
git diff --check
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

# 启动回环 HTTP 服务，在本机无头 Edge 中检查页面功能
node demo/playground_browser.js

# 构建供验证脚本和基准复用的 native release CLI
moon build --target native --release --deny-warn cmd/main

# 验签并对拍内核、WasmGC 自举执行和 WASI CLI
python demo/verify_oracle.py

# 使用 wasm-tools 1.264.0，先运行静态门禁，再运行优化器回归
python demo/verify_spec.py --spec-dir /path/to/WebAssembly/spec

# 单独运行静态规范门禁和三条 WAT 对拍路径
python demo/verify_validate.py --spec-dir /path/to/WebAssembly/spec
python demo/verify_wat.py --spec-dir /path/to/WebAssembly/spec

# 使用 PATH 中的 wasm-tools 和 Node.js，执行四档优化和 WAT 属性对拍
python demo/verify_property.py

# 复现本机三档基准，wasm-opt 在 PATH 中时加入 Binaryen
python demo/benchmark.py --repeat 5

# 构建三个同级项目的语料，要求 PATH 中有 wasm-opt v133、wasm-tools、Node 和 moonrun
python demo/verify_corpus.py --repeat 5

# 提供从 7d244da 构建的 native release CLI，生成 W4 三方对照及 Binaryen 消融报告
python demo/verify_corpus.py --reuse --repeat 5 --baseline-cli /path/to/7d244da/main
python demo/profile_w4.py --baseline-cli /path/to/7d244da/main
```

浏览器巡检要求 Node.js 能解析本机的 `playwright` 包。可将 `NODE_PATH` 指向已有的 `node_modules`，也可设置 `PLAYGROUND_BROWSER=chrome` 改用本机 Chrome。

## License & Third-Party Notices

- Project license: [Apache-2.0](LICENSE)
- Upstream & compiled artifact notices (`moonbitlang/core` Apache-2.0 §4(d) & embedded Go/V8/fdlibm/musl/FreeBSD/Zlib notices for `demo/fixtures/*.wasm` and `docs/moon-wasm-opt.js`): see [NOTICE](NOTICE), [demo/fixtures/NOTICE](demo/fixtures/NOTICE), [docs/NOTICE](docs/NOTICE), and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
