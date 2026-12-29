# moon-wasm-opt

**30 秒本地验收**　仓库根目录运行 `python3 demo/quickstart_verify.py`（Windows 可用 `python`）。需 Python 3、MoonBit 工具链含 moonrun、Node.js 24 和已同步的 CLI 依赖。脚本检查根库、构建 Wasm CLI、运行三档纯 MoonBit 自验证，再对线性和 GC 内核做 MoonBit 与 V8 双验证。首次下载和构建时间另计。[脚本](demo/quickstart_verify.py)

**[12 月验收评审导览 · 3 分钟核验](docs/JUDGING.md)** · 266 套官方规范对拍、16+2 份三档实测、纯 MoonBit 等价自验证、复现命令与覆盖边界

[![Live Browser Playground](https://img.shields.io/badge/Live%20Demo-GitHub%20Pages%20(Zero%20Upload)-047857?style=for-the-badge)](https://sam-hui-dot.github.io/moon-wasm-opt/)
[![CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml/badge.svg)](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml)
[![Mooncakes](https://img.shields.io/badge/mooncakes-Sam--Hui--dot%2Fmoon--wasm--opt-orange)](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt)

![moon-wasm-opt Playground 演示](docs/demo.gif)

动图由仓库脚本驱动真实的本地 Playground 自动截帧合成，界面更新后可用 `python demo/make_demo_gif.py` 一键重跑。

纯 MoonBit 实现的 **WebAssembly Core 与 WasmGC 优化器、静态验证器、参考解释器、WAT 工具链、Component Model 二进制检查与优化工具和零上传浏览器工作台**。

项目以**全目标纯 MoonBit 核心库**（`Sam-Hui-dot/moon-wasm-opt`，支持 `wasm` / `wasm-gc` / `js` / `native`）、**命令行工具**（`cmd/main`）与**零上传浏览器工作台**（`web/` + [GitHub Pages](https://sam-hui-dot.github.io/moon-wasm-opt/)）三形态交付。能够直接解析、优化并重编码真实 MoonBit 1.0 `--release` Linear Wasm 与 WasmGC 产物。验证覆盖 V8 和 `wasm-tools` 二进制验签、官方 WebAssembly Core / GC 套件，以及真实 fixture 的优化前后运行对拍。

## W26 · 组件体积与真实命令（开发分支）

[逐段表](docs/wasi-sections.md)解释了 W25 三件 WASI 命令在 `-O1` 下为何合计比 Binaryen 拆装大 7,062 B。两边同时去除元数据后，Moon 合计小 4,713 B。W26 保留 `-O1` 的名称和调试契约，`-O2` 与 `-Oz` 递归清理组件层的名称与生产工具信息。[验证记录](docs/JUDGING.md#w26)覆盖 wazero Go CLI、Rust cat、三条既有命令、Core 与 jco 执行、[wite 同输入对照](docs/wite-comparison.md)和[单一 CLI 回执](docs/verification-receipt.json)。发布版本仍为 0.13.0。

## W25 · WASI 0.2 命令与同输入对照（历史记录）

[Wasmtime 52.0.1 矩阵](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/JUDGING.md#w25)用三个命令测试参数、环境变量、二进制标准输入、两路输出和成功／失败退出。原件与 `-O1 / -O2 / -Oz` 共 40 次执行均符合预期。拆包后用 Binaryen v133 分别优化再重打包的 30 次执行也一致。三个整包合计从 460,830 B 缩至 `-Oz` 的 299,380 B。原始 `wasi-cli` 的占位宿主另列为陷阱对照。

[同输入逐件结果](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/wite-comparison.md)覆盖 18 个核心模块与 20 个组件，列出 moon-wasm-opt、固定提交的 mizchi/wite 和核心模块上的 Binaryen 数据。[JSON](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/wite-results.json)保留构建、校验和运行结果。W25 未改动优化器或已发布的 0.13.0，当时沿用了 W24 计时。

## W24 · 完整组件执行与生态定位

W24 已纳入 [0.13.0 发布](docs/release-verification.json)。核心库仅依赖 `moonbitlang/core`，CLI 工具使用官方 `moonbitlang/async`。独立验证脚本使用 Node 24 和锁定的 jco 1.44.0，不进入库或 CLI 的依赖图。

| 工具 | 主要工作 |
| --- | --- |
| moon-wasm-opt | 在二进制后端按档位改写指令、优化 WasmGC，递归优化多模块组件内的 Core。体积和 CLI 耗时对照 Binaryen v133。 |
| [mizchi/wite](https://github.com/mizchi/wite) | 管理组件构建与依赖、WAC 组合、DCE 和开发服务，也支持组件优化。 |
| [Milky2018/wasmoon](https://github.com/Milky2018/wasmoon/blob/main/modules/wasmoon/README.mbt.md) | 提供 Wasm 运行时、解释器和原生 JIT。 |

`python demo/verify_component.py` 将原件及三档产物整个交给 jco，逐项比较返回、回调、资源析构和预期 trap。历史六组件与 Bytecode Alliance 的四份上游组件分组计时。三份历史 CLI 壳在占位宿主内只验证 trap，真实命令行行为由独立的 Core 宿主测试覆盖。

上游四件原始合计 282,403 B。与拆包后逐个 Core 调用 Binaryen v133 再重装的结果相比，`-O1` 因保留 DWARF 而跳过三件的 Core #0，四件完整文件均较大，去 Custom 后仍合计多 31,028 B。`-O2` 四件完整文件均较小，去 Custom 后合计多 6,455 B。`-Oz` 完整文件合计 154,207 B，对照为 195,045 B，去 Custom 后分别为 154,011 和 156,704 B。

[完整矩阵与回执复现](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/JUDGING.md#w24) · [上游来源、许可与逐件实测](docs/external-corpus.md#w24) · [历史组对照与边界](docs/known-gaps.md#w24) · [机器回执](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/verification-receipt.json)

## 与工具链内置 `~/.moon/bin/moon-wasm-opt` 的定位区分

MoonBit 官方工具链自带一个约 10 MB 的本地 C++ Binaryen 二进制（`~/.moon/bin/moon-wasm-opt`），用于本地构建链路的离线后处理。本仓库 `Sam-Hui-dot/moon-wasm-opt` 的定位与之互补，核心差异在于：

- **可编程纯 MoonBit 核心库（全目标）**：可直接 `moon add` 编译进 `wasm` / `wasm-gc` / `js` / `native` 业务程序、边缘 Worker、IDE 扩展或前端工具链，无需子进程调用本机 C++ 二进制；
- **内置可观测性与零上传工作台**提供二进制体积账单、SVG Treemap、逐 Pass 减重瀑布图、WAT 编辑、即时汇编和完整模块反汇编，并列显示纯 MoonBit 与浏览器 `WebAssembly.validate()` 的结果。
- **同机对照**涵盖端到端耗时、压缩率和运行行为。不同档位和模块的耗时各有优势，实测数据见下方。剩余压缩差距与演进路线见 [已知差距](docs/known-gaps.md)。

## 核心能力（仓库源码）

- **Wasm 2.0 + WasmGC 二进制编解码器**（`types.mbt`, `leb128.mbt`, `decoder.mbt`, `encoder.mbt`）
  - 覆盖全部 13 个标准段（含 WasmGC `rec` / `sub` / `sub final` / `struct` / `array` / `func` 复合类型、`Tag`、`DataCount`、全部 8 种 `Element` 与 3 种 `Data` 段形态）。直接解码再编码时，自定义段载荷无损保留。编码器将所有自定义段统一写在标准段之后，不保证原始段序或整个文件逐字节一致；
  - 覆盖核心控制流、变量、表、内存、数值、引用、`0xFC` bulk-memory / 饱和转换、`0xFB` WasmGC（`struct.*` / `array.*` / `ref.test` / `ref.cast` / `br_on_cast` / `i31`）、`try_table` 异常处理与 `0xFD` SIMD 指令。
- **纯 MoonBit 静态规范验证器**检查段顺序与索引、常量表达式、iso-recursive 类型等价和子类型、多态操作数栈、非空局部变量初始化与多值控制流。支持 WasmGC、核心 SIMD 与 relaxed SIMD、`try_table`、tail call、bulk memory、memory64 和 multi-memory。函数体诊断带函数索引和二进制字节偏移。
- **Core Wasm 与 WasmGC 参考解释器**复用二进制解码和规范验证。支持多模块链接、32/64 位内存与表、多值控制流、尾调用、GC 对象、引用与强转、`try_table`、SIMD 与 relaxed SIMD。执行采用显式调用帧和控制帧，燃料、调用深度和 guest trap 通过结构化 `Trap` 返回。命令行和浏览器可运行同一个纯 MoonBit 核心。 [解释器边界](docs/known-gaps.md#reference-interpreter)
- **双向 WAT 工具链**在 MoonBit 中解析文本、解析符号并构造同一套模块 AST。支持折叠与线性指令混写、内联导入导出及段缩写、WasmGC、批量内存、SIMD 和异常处理。浮点字面量按目标宽度精确舍入，打印保留 NaN 载荷、符号零和向量立即数。语法诊断返回 1 起始的行号和列号。
- **Component Model 检查与优化**识别预标准 `0x0d` binary layer 1，递归读取组件段和内嵌 Core Wasm 或 WasmGC 模块，输出段和模块字节数、依赖关系、验证结果与 WIT 风格接口摘要。在工作台上传组件或选择内置嵌套 WasmGC 示例，即可查看各模块的缩减或跳过原因，下载重写后的组件。 [组件二进制格式](https://github.com/WebAssembly/component-model/blob/main/design/mvp/Binary.md)
- **可报告的 Pass 与 12 路按函数追踪的增量管线**支持 `-O1`、`-O2`、`-Os` 和 `-Oz`。
  - **全程序与表达式优化**
    - `wasmgc-type-refine`（`opt_type_refine.mbt`）：全程序不可变结构体字段常量传播（`GUFA-Const`）、任意非尾部写后不读结构体字段安全重排裁剪、未逃逸内部函数非空形参收紧与块内非空流传播（消除冗余 `ref.as_non_null`/`ref.is_null`/`br_on_null`）；
    - `wasmgc-struct-inference`（`opt_gc_struct_inference.mbt`）汇总私有结构体的构造点，收紧不可变引用字段。具有单一目标的闭包可改为直接调用，包括无写入的私有可变字段和封闭递归组。改写保留接收者求值和空引用 trap。
    - `cse-v2`（`opt_cse_v2.mbt`）：单次使用纯局部下沉（`Local Sinking`）、块内小常数/局部拷贝转发，以及按预计字节收益提炼重复出现的纯表达式、不可变 `struct.get` 和大常数（`Cost-Gated Hoisting`）。指令按实际 LEB128 长度计费。`cse_local_cost` 在同类型末组追加局部变量时只计组内数量的 LEB128 增量，新建组时计入组数的 LEB128 增量、数量字段和实际类型编码（含具体堆类型索引）。
    - `merge-similar` 与 `merge-similar-calls` 共享结构相同的函数体。数值与 SIMD 字面量、同型不可变全局读取、同签名直接调用和同型 `ref.func` 可作为差异槽位。共享同一实参向量的槽位复用形参。导出与表项保留原函数身份，可消除的单次直接调用绕过 thunk。
    - `outline-sequences` 对直线指令区域滚动扫描，`-Oz` 在两个后端均用 8、12、16、24、32、48 指令窗口，提取重复算术、内存访问、调用与 WasmGC 对象操作。单索引复用滚动指纹，先用编码收益上界排除不可能回本的短序列，再复用类型和局部绑定完全相同的候选验证结果，并在长区域处理后尝试短 GC 序列。外提候选必须缩小整个编码模块，并通过静态验证。原有冷 trap 外提仍由 `outline` 提供。
  - **结构体、局部表达式与控制流**
    - `guard-exits`（`opt_guard.mbt`）让多个短路检查共享冷陷阱出口，保持条件求值顺序，并用带值分支精简符合条件的提前返回。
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
  8. `wasmgc-opt`：WasmGC 验证器安全的静态冗余 `ref.cast`/`ref.cast_null`/`ref.as_non_null` 消除、`ref.func + call_ref -> call` 去虚化、`ref.is_null`/`ref.test` 与 `i31` 常量折叠，以及无逃逸的即时结构体读取和固定数组长度折叠；
  9. `simplify-cfg`：`i32.eqz + if` 条件反转、`if -> br_if` 规约、提前终止分支的 `else` 展平、`br_table` 尾部默认项裁剪与冗余嵌套空 `block` 合并；
  10. `code-folding` 折叠纯条件分支，并提取可安全复用的公共尾指令。
  11. `dce-instr`：消除 `nop`、`unreachable`/`return`/`br` 后的不可达死代码以及无分支目标的冗余 `block`/`loop`；
  12. `local-dse`：基于 `LocalBitSet` 的精确结构化后向活跃分析（含 `loop` 不动点与 `try_table` 异常路径保活）、死存储消除与直行基本块复制传播；
  13. `coalesce-locals`：稠密位矩阵干涉图 + 复制亲和贪心图着色局部槽位合并（保护入口活跃零初始化局部、安全复用死亡参数槽位，支持 `--no-coalesce`）；
  14. `local-opt`：移除未使用局部变量声明、按引用频次优先分配 1 字节 LEB128 槽位并按类型合并 `LocalGroup`；
  15. `module-dce` 使用工作队列追踪函数和全局可达性，清理未引用的 `RecGroup` 和声明式元素中的失效引用，保留仍在使用的 `ref.func` 声明。
  16. `merge-funcs (ICF)`：缓存规范化自调用指令体的 FNV-1a 指纹，命中时逐字节比较，并在重定向能产生新相同体时继续合并；
  17. `inline` 按被调用方优先的顺序处理调用，使用调用图强连通分量排除递归边，再计算函数体长度前缀、局部声明、参数绑定和可回收函数条目的字节成本。支持多参数栈转发、多值栈展开与 `--no-inline`。
  18. `opt-data` 裁剪主动 Data 段首尾的零字节，并拆分较长的零区间。
  19. `pack-func-indices` 按引用频次分配较短的函数索引，重写调用和引用，按全模块字节收益接受变更。
  20. `pack-type-indices` 在尺寸档按使用频度前移 WasmGC 类型，在前 128 项内优先让高频堆类型和块类型使用前 64 个有符号短索引，保持递归组完整和类型依赖顺序，只接受实际编码更小的模块。
  21. `wasmgc-private-types` 在 `-Oz` 下拆分私有递归组的最小强连通分量，缩短无继承关系的私有类型头，再结合去重与 DCE 删除冗余类型。边界抽象引用按堆类型层级传播，只有使用显式内外引用转换的模块才把 externref 当作 anyref。模块边界和动态类型检查涉及的组保留原有身份。发现类型碰撞时仅回退受影响的组和依赖。
  22. `wasmgc-closed-fields` 汇总私有封闭继承树的字段读写，收紧只读字段并裁剪未读尾部字段。`wasmgc-inline-signatures` 将可回收的函数体、Function 条目和独有签名纳入内联预算，并在清理后按实际编码体积验收。
  23. `wasmgc-local-struct-sra` 对非逃逸的局部结构体做标量替换，支持不可变字段和可变字段。允许通过单写局部别名读取字段。分配和每次拷贝都必须支配各自的读取。
  24. `wasmgc-array-literals` 将新建数值数组的连续常量写入编码为私有被动数据段和 `array.new_data`。只有把数据段及段头也计入后全模块仍更小时才接受。
  25. `-Oz` 的 `inline-after-outline`（GC 为 `wasmgc-inline-after-outline`）按直接调用次数分摊私有小函数及独有签名的回收预算，清理剩余单用私有函数，把拷贝和小常量传播到单入口块及分支，并允许入口零值已失活的同型槽位参与合并。
  26. `-Oz` 的 `compact`（GC 为 `wasmgc-compact`）将临时值留在栈上，提取分支公共语句和尾指令，合并布尔条件。标量内存读写保持原顺序和陷阱。只有条件和两臂都可安全重排时才将结果分支改写为 `select`。
  27. `-Oz` 的 `forward-operands` 将独立的常量和局部读取提前，让暂存值直接作为后续操作数。保留内存与调用的顺序，检查循环和异常路径后才删除死写。
  28. `unused-imports` 默认关闭。所有预设都保留未引用的导入，以便实例化时检查宿主是否提供了类型匹配的值。仅在闭环部署中确认宿主满足全部原导入且属性读取无可观察副作用后，才可用 `opt --prune-unused-imports` 或 `opt_config(prune_unused_imports=true)` 清理未用的函数、全局、表、内存和标签导入。开启后可能掩盖链接错误。[实测收益与限制](docs/external-corpus.md#字符串导入与可达性)
  29. `wide-locals` 对跨过单字节索引边界的大函数补做一次活跃区间合并。每函数最多处理 2,048 个参数和局部槽位。
  30. `pool-integers` 在尺寸档和 `-O1` 中用私有不可变全局存放高频长整数。计入声明与索引成本，只接受静态验证通过且整文件更小的候选。`-O2` 保留立即数。
  31. `-Oz` 的 `outline-branches` 将重复的无返回值分支提取为私有函数。条件先求值，局部读取按类型捕获，分支内的调用、内存操作与陷阱保持原有顺序。整模块通过静态验证且编码更小时才采用。`compact` 同时将可安全提前计算的 0/1 判断合并为按位与或，读取结构体字段时要求局部引用静态非空。

W24 在保留除 `name`、`producers`、`license`、`target_features` 以外的自定义段时，导入清理和类型、函数索引重排都会跳过。`-O1` 同时关闭会提前删除类型或函数的去重、模块 DCE、DAE 和 ICF。自定义段中的代码偏移仍可能因指令优化失效。

## 实测验证结果

### W23 外部应用与多模块 Component（2026-12-27，独立分支）

W23 以 `c4d256d` 为同机基线，沿用 W21 的 Core 输入和三档参数。W23 测量时版本为 `0.12.1`，默认 `prune_unused_imports = false`。按完整文件计，外部八份 `-O1`、`-O2`、`-Oz` 分别胜 **7/8、8/8、8/8**。其中 `-O2` 的 moonflac GC、MoonJLS 和 cutoff 分别比 v133 小 **531、346、49 B**。cutoff 去掉双方自定义段后仍多 24 B。`-O1` 剩 a3dfm 多 1,230 B。

16 份总表沿用固定 10 份加原外部 6 份，cutoff 和 MoonJLS 只计入外部八份。每格为总字节 / CLI 墙钟 ms，预热一次、三方轮换三次，逐文件取中位数再相加。

| 档位 | W22 B / ms | W23 B / ms | v133 B / ms | 较 W22 B | 较 v133 B | 耗时较 v133 | 体积胜场 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | 4,675,311 / 2,657.8 | 4,661,429 / 3,009.4 | 4,832,356 / 4,065.7 | -13,882 | -170,927 | -25.98% | 14/16 |
| -O2 | 4,363,530 / 7,867.9 | 4,344,394 / 8,147.3 | 4,484,274 / 14,923.1 | -19,136 | -139,880 | -45.40% | 13/16 |
| -Oz | 3,927,563 / 13,402.6 | 3,915,238 / 13,864.6 | 4,237,046 / 19,725.1 | -12,325 | -321,808 | -29.71% | 14/16 |

六进程 `-O2` 热执行复测（正反轮换，预热 72 批、计时 72 批）相对 W22 的变化为 −3.73% 至 +1.55%。MoonJLS 仍慢 1.55%，此前三轮 24 批的汇总差为 +7.40%。单独撤掉低收益标量提取未改善该项。完整样本不能证明零退化，详见消融记录。

六组件输入共 2,381,606 B。W23 复用原树校验时解析的 Core，直接校验流水线返回的候选 AST，并核对导入导出 ABI。v133 不直接接受这六个组件，对照路径包含拆包、12 次 Core 优化和重新封装。每格为完整 B / 首次进程 ms / 另三次轮换的逐文件中位数之和 ms。三档总量均更小且用时更短。逐文件看，Linear 三档均由 v133 输出更小，moon-tla 在 `-Oz` 下也由 v133 更快。

| 档位 | W22 | W23 | 拆包 + v133 + 重封装 | W23 去元数据净省 B | 轮换较 W22 | 轮换较 v133 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | 1,919,224 / 2,017.4 / 1,760.9 | 1,914,408 / 1,611.1 / 1,316.2 | 1,990,793 / 1,983.3 / 1,900.8 | 467,198 | -25.26% | -30.76% |
| -O2 | 1,783,242 / 4,219.0 / 3,638.4 | 1,776,407 / 3,628.3 / 3,586.0 | 1,830,674 / 5,244.1 / 5,139.4 | 604,198 | -1.44% | -30.22% |
| -Oz | 1,572,548 / 6,326.8 / 5,914.4 | 1,568,208 / 5,874.3 / 5,874.8 | 1,714,947 / 6,908.1 / 6,869.0 | 812,397 | -0.67% | -14.47% |

[外部逐段剖析与三档数据](docs/external-corpus.md#w23-外部应用2026-12-27) · [固定语料、V8 热执行与组件逐项计时](docs/known-gaps.md#w23)

### W21 实测摘要（2026-12-25，`main` 分支）

当前 Mooncakes 正式发布版本为 **`0.13.0`**（涵盖 W21–W24 与 `moon 0.1.20261218` 兼容），核心库仅依赖 `moonbitlang/core`，CLI 工具使用官方 `moonbitlang/async`，默认 `prune_unused_imports = false` 与零输入特判。W20（`d9c660f` 独立基线）、W21、Binaryen v133 在同机 Windows x64 上从相同原件串行轮换复测（预热 1 次、计时 3 次取逐文件中位数之和，含 CLI 启动与读写）：

| 档位与输入 | W20 ms | W21 ms | v133 ms | W21 较 W20 | W21 较 v133 | W20 B | W21 B | v133 B | Δ vs W20 | Δ vs v133 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 · 固定 10 | 1,472.8 | 1,505.4 | 1,746.2 | +2.2% | -13.8% | 2,573,388 | 2,567,624 | 2,667,937 | -5,764 | -100,313 | 9 / 1 |
| -O1 · 外部 6 | 1,393.8 | 1,368.1 | 1,448.6 | -1.8% | -5.6% | 2,116,180 | 2,107,687 | 2,164,419 | -8,493 | -56,732 | 5 / 1 |
| -O1 · 合计 16 | 2,866.6 | 2,873.4 | 3,194.7 | +0.2% | -10.1% | 4,689,568 | 4,675,311 | 4,832,356 | -14,257 | -157,045 | 14 / 2 |
| -O1 · 增量 2 | 104.2 | 130.0 | 112.0 | +24.8% | +16.1% | 123,539 | 122,868 | 122,580 | -671 | +288 | 1 / 1 |
| -O2 · 固定 10 | 3,403.8 | 4,228.2 | 6,227.8 | +24.2% | -32.1% | 2,407,893 | 2,378,586 | 2,449,135 | -29,307 | -70,549 | 7 / 3 |
| -O2 · 外部 6 | 3,540.1 | 4,130.7 | 6,659.1 | +16.7% | -38.0% | 2,010,315 | 1,984,944 | 2,035,139 | -25,371 | -50,195 | 5 / 1 |
| -O2 · 合计 16 | 6,943.8 | 8,358.9 | 12,886.9 | +20.4% | -35.1% | 4,418,208 | 4,363,530 | 4,484,274 | -54,678 | -120,744 | 12 / 4 |
| -O2 · 增量 2 | 244.7 | 264.1 | 707.8 | +7.9% | -62.7% | 114,761 | 112,312 | 110,588 | -2,449 | +1,724 | 0 / 2 |
| -Oz · 固定 10 | 6,623.3 | 7,011.9 | 8,411.6 | +5.9% | -16.6% | 2,121,214 | 2,101,634 | 2,294,238 | -19,580 | -192,604 | 8 / 2 |
| -Oz · 外部 6 | 6,696.8 | 6,947.5 | 9,007.7 | +3.7% | -22.9% | 1,845,626 | 1,825,929 | 1,942,808 | -19,697 | -116,879 | 6 / 0 |
| -Oz · 合计 16 | 13,320.1 | 13,959.3 | 17,419.3 | +4.8% | -19.9% | 3,966,840 | 3,927,563 | 4,237,046 | -39,277 | -309,483 | 14 / 2 |
| -Oz · 增量 2 | 362.5 | 403.1 | 944.7 | +11.2% | -57.3% | 106,046 | 104,788 | 107,250 | -1,258 | -2,462 | 2 / 0 |

- **三档体积与耗时**：相对 W20，W21 在合计 16 份上 `-O1` / `-O2` / `-Oz` 分别再缩减 **14,257 B / 54,678 B / 39,277 B**，对 Binaryen v133 的总体积领先扩大至 **-157,045 B / -120,744 B / -309,483 B**（去 Custom 差分别为 **-157,779 / -119,710 / -308,449 B**），同时三档合计 16 份优化器总耗时均快于 v133（`-10.1% / -35.1% / -19.9%`）。`-Oz` 保持外部 8/8 全胜（外部 6 + 增量 2）。
- **`-O2` 落后外部样本收窄**：`MoonLean GC` 在默认保留未使用导入（911 B）的前提下由 `+3,590 B` 翻转为 **`-246 B`** 领先 v133；`moonflac GC` 由 `+1,627 B` 降至 **`+280 B`**；增量组 `cutoff` 由 `+2,875 B` 降至 **`+1,248 B`**、`MoonJLS` 由 `+1,298 B` 降至 **`+476 B`**（`MoonJLS -O1` 亦翻转为 `-41 B`）。
- **W21 落地通用 Pass**：跨块 `local-cse` 与 `prop_copies_seq` 通过共享写入日志减少子块写集合分配，`local-cse` 还用计数器记录副作用。频繁写入时，反复扫描表达式表或别名表以使条目失效，最坏时间复杂度可达 `O(N²)`。其他改进包括高频定义全局索引紧凑化（`pack-global-indices`）、不可变非空 `struct.get` 直线提炼（`cse-v2`）、冗余 `ref.as_non_null` 与死读 GC 清理（保留空引用 trap）、`i32`/`i64` 旋转移位与布尔 `select` 窥孔、对称 `else` 终结展平与**短路拆分 trap 守卫**、未导出零引用单内存裁剪、多参数纯栈转发 thunk 内联，以及线性 Wasm `-O2` 的 `inline-signatures` 与算术操作数前传。
- **已撤回的 `-O2` 试验**：曾试验在 `-O2` 将短路 trap 守卫合并为 `i32.or`，虽可进一步缩减 `cutoff`/`MoonJLS`，但 6 进程加长 V8 热执行消融显示 `moonflac` 较 Batch 1 退化 **+14.53%**（较 W20 `+6.09%`）、`moon-cel-gc` 较 Batch 1 退化 `+3.64%`、`mooncalc` 较 W20 退化 `+3.37%`，已果断撤回并改为保持短路与比较分支融合的拆分守卫，详细数据见 [已知差距](docs/known-gaps.md#w21-fixed-results) 与 [外部语料](docs/external-corpus.md#w21-外部实测)。

### W20 历史基线（2026-12-17，对应已发布 `0.11.0`）

W20 核心库仅依赖 `moonbitlang/core`，CLI 工具使用官方 `moonbitlang/async`，默认 `prune_unused_imports = false`。W19、W20、Binaryen v133 在同机 Windows x64 上从相同原件串行轮换复测（预热 1 次、计时 3 次取逐文件中位数之和，含 CLI 启动与读写）。全 18 份输入在 `-O1` / `-O2` / `-Oz` 下的 54 份产物均与 W19 的 SHA-256 逐字节一致，同时三档优化器总耗时均低于 Binaryen v133：

| 档位与输入 | W19 ms | W20 ms | v133 ms | W20 较 W19 | W20 较 v133 | W20 字节 / v133 字节 | W20 字节差 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 · 固定 10 | 2,263.6 | 1,945.8 | 2,068.1 | -14.04% | -5.9% | 2,573,388 / 2,667,937 | -94,549 | 9 / 1 |
| -O1 · 外部 6 | 1,733.1 | 1,273.4 | 1,480.2 | -26.52% | -14.0% | 2,116,180 / 2,164,419 | -48,239 | 5 / 1 |
| -O1 · 合计 16 | 3,996.7 | 3,219.2 | 3,548.3 | -19.45% | -9.3% | 4,689,568 / 4,832,356 | -142,788 | 14 / 2 |
| -O1 · 增量 2 | 86.0 | 69.9 | 95.5 | -18.71% | -26.8% | 123,539 / 122,580 | +959 | 0 / 2 |
| -O2 · 固定 10 | 5,118.2 | 4,141.3 | 7,308.0 | -19.09% | -43.3% | 2,407,893 / 2,449,135 | -41,242 | 7 / 3 |
| -O2 · 外部 6 | 3,639.7 | 3,168.9 | 6,508.4 | -12.93% | -51.3% | 2,010,315 / 2,035,139 | -24,824 | 4 / 2 |
| -O2 · 合计 16 | 8,757.9 | 7,310.2 | 13,816.4 | -16.53% | -47.1% | 4,418,208 / 4,484,274 | -66,066 | 11 / 5 |
| -O2 · 增量 2 | 240.0 | 192.6 | 637.7 | -19.77% | -69.8% | 114,761 / 110,588 | +4,173 | 0 / 2 |
| -Oz · 固定 10 | 10,828.2 | 6,977.2 | 9,336.6 | -35.56% | -25.3% | 2,121,214 / 2,294,238 | -173,024 | 8 / 2 |
| -Oz · 外部 6 | 8,002.9 | 5,643.9 | 8,792.6 | -29.48% | -35.8% | 1,845,626 / 1,942,808 | -97,182 | 6 / 0 |
| -Oz · 合计 16 | 18,831.1 | 12,621.1 | 18,129.2 | -32.98% | -30.4% | 3,966,840 / 4,237,046 | -270,206 | 14 / 2 |
| -Oz · 增量 2 | 391.7 | 282.6 | 864.0 | -27.86% | -67.3% | 106,046 / 107,250 | -1,204 | 2 / 0 |

`-Oz` 保持 270,206 B 的 16 份总体积优势与外部 8/8 全胜（外部 6 + 增量 2）。`-O2` 的通用边界判断合并试验曾让 cutoff 和 MoonJLS 分别减少 1,190 B 和 420 B，但六进程加长 V8 复测使 mooncalc 与 moon-cel GC 热执行中位数分别上升约 3.3% 和 3.9%，因此已撤回，未计入 W20 结果。

本轮通用提速包括增量函数验证、函数体长度与脏标记复用、候选尺寸估算、定长局部计数表、循环活跃分析优化、数组容量复用，以及 DCE/ICF 后的精确失效传播。规范优化样本为 `219,924 → 176,780 B`（较 W19 增加 13 B，已记录，未为其添加特判）。

### 1. W19 三档体积与耗时（历史对照基线）

W19 在固定 10 份和原外部 6 份上，`-O1`、`-O2`、`-Oz` 总体积分别比 Binaryen v133 小 **142,788、66,066、270,206 B**。`-Oz` 比 W18 再少 **103,357 B**。`-O2` 优化耗时相对 W18 为 -1.2%，相对 v133 为 -9.0%。`-Oz` 优化耗时比 W18 增加 4.8%，比 v133 高 53.3%。

2026-12-17，Windows x64，MoonBit 0.1.20261126。W18（`00027e7`）与 W19 的原生 release CLI 均保持 `prune_unused_imports = false`。三方从同一原件独立优化，预热一次，轮换顺序串行计时三次。时间为逐文件中位数之和，含启动与读写，校验另计。部分计时与本机其他回归重叠，耗时受系统负载影响。差值为 W19 减 v133，去 Custom 差扣除双方自定义段及段头。胜负按完整文件字节数统计，cutoff 与 MoonJLS 单列。

| 档位与输入 | W18 B / ms | W19 B / ms | v133 B / ms | 完整差 B | 去 Custom 差 B | 耗时较 v133 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 · 固定 10 | 2,573,388 / 3,010.5 | 2,573,388 / 3,009.2 | 2,667,937 / 2,099.6 | -94,549 | -95,005 | +43.3% | 9 / 1 |
| -O1 · 外部 6 | 2,116,180 / 3,888.1 | 2,116,180 / 3,792.8 | 2,164,419 / 2,109.3 | -48,239 | -48,517 | +79.8% | 5 / 1 |
| -O1 · 合计 16 | 4,689,568 / 6,898.5 | 4,689,568 / 6,802.0 | 4,832,356 / 4,208.9 | -142,788 | -143,522 | +61.6% | 14 / 2 |
| -O1 · 增量 2 | 123,539 / 111.8 | 123,539 / 119.4 | 122,580 / 119.5 | +959 | +865 | -0.1% | 0 / 2 |
| -O2 · 固定 10 | 2,407,893 / 7,069.8 | 2,407,893 / 6,775.0 | 2,449,135 / 7,674.1 | -41,242 | -40,520 | -11.7% | 7 / 3 |
| -O2 · 外部 6 | 2,010,315 / 7,323.1 | 2,010,315 / 7,448.5 | 2,035,139 / 7,953.4 | -24,824 | -24,512 | -6.3% | 4 / 2 |
| -O2 · 合计 16 | 4,418,208 / 14,393.0 | 4,418,208 / 14,223.5 | 4,484,274 / 15,627.4 | -66,066 | -65,032 | -9.0% | 11 / 5 |
| -O2 · 增量 2 | 114,761 / 335.9 | 114,761 / 303.4 | 110,588 / 907.3 | +4,173 | +4,319 | -66.6% | 0 / 2 |
| -Oz · 固定 10 | 2,180,885 / 14,199.5 | 2,121,214 / 14,532.8 | 2,294,238 / 9,926.5 | -173,024 | -172,302 | +46.4% | 8 / 2 |
| -Oz · 外部 6 | 1,889,312 / 18,067.2 | 1,845,626 / 19,294.6 | 1,942,808 / 12,144.9 | -97,182 | -96,870 | +58.9% | 6 / 0 |
| -Oz · 合计 16 | 4,070,197 / 32,266.7 | 3,966,840 / 33,827.5 | 4,237,046 / 22,071.3 | -270,206 | -269,172 | +53.3% | 14 / 2 |
| -Oz · 增量 2 | 108,945 / 506.9 | 106,046 / 536.7 | 107,250 / 1,082.2 | -1,204 | -1,058 | -50.4% | 2 / 0 |

两项改写仅在 `-Oz` 启用。cutoff、MoonJLS、线性 moon-cel 从比 v133 大 1,590、105、4,368 B 变为小 464、740、27,020 B。策略冻结后复测 moonflac，三档相对 v133 分别为 −387、+1,627、−757 B。 [固定逐项](docs/known-gaps.md#w19-fixed-results) · [外部逐项](docs/external-corpus.md#w19-外部实测)

### 2. 真实语料的运行校验

W21 外部八份 72/72 个输出全部通过 MoonBit、V8 与 `wasm-tools 1.264.0` 校验，三方（W20、W21、v133）各 24/24 项宿主探针与原件一致。固定组 10 份由 `quickstart_verify.py`、`build_web.py`（5/5 `WEB_SMOKE_OK`）及下方 V8 运行基准复核（固定组完整 90 输出探针 `verify_corpus.py` 本轮未重跑，详见 W19 历史基线）。 [固定组探针](demo/verify_corpus.py) · [外部探针](demo/verify_external.py)

**W21 Node 24.14.1 / V8 13.6.233.17 的 `-O2` 实测（2026-12-25）**。每格依次为文件 B / 优化器 ms / 冷启动 ms / 热执行每批 ms。运行脚本单独计时，冷启动在新进程内只计编译和实例化，预热 1 次、测 7 次。热执行复用实例，预热 7 批、测 14 批。原件和三方（W20 基线 / W21 / v133）三档产物轮换，逐批核对结果，取中位数。每组批量不同，百分比只在同一行比较。

| 工作负载 | W20 | W21 | v133 | 热耗时较 W20 | 热耗时较 v133 |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 368,765 / 700.0 / 3.347 / 2.974 | 366,686 / 691.4 / 3.320 / 3.249 | 382,007 / 1,188.3 / 3.332 / 3.073 | +9.3% | +5.8% |
| moon-cel-linear | 492,575 / 611.8 / 2.022 / 9.742 | 486,144 / 798.4 / 1.457 / 10.156 | 498,732 / 1,953.2 / 1.389 / 9.297 | +4.3% | +9.2% |
| mooncalc | 589,434 / 1,355.2 / 5.602 / 2.586 | 582,141 / 1,410.1 / 6.566 / 2.887 | 597,462 / 1,499.0 / 6.809 / 2.331 | +11.6% | +23.8% |
| a3dfm | 291,297 / 367.6 / 2.365 / 2.213 | 286,912 / 495.3 / 1.745 / 2.044 | 293,911 / 928.8 / 1.608 / 2.682 | -7.6% | -23.8% |
| moonflac | 54,991 / 79.2 / 0.753 / 2.763 | 53,644 / 105.5 / 0.811 / 2.414 | 53,364 / 254.3 / 0.919 / 2.573 | -12.6% | -6.2% |
| kernel-wasm | 7,708 / 27.0 / 0.609 / 4.508 | 7,585 / 27.3 / 0.405 / 4.261 | 7,106 / 63.8 / 0.295 / 4.606 | -5.5% | -7.5% |
| kernel-wasmgc | 4,326 / 26.7 / 0.412 / 21.482 | 4,295 / 23.6 / 0.316 / 22.036 | 4,282 / 48.4 / 0.396 / 20.375 | +2.6% | +8.2% |

单进程 14 批采样受 V8 TurboFan 分层编译和 OS 调度波动影响较大；在独立的 **6 进程加长 `-O2` 复测**（6 个独立 Node 进程 × 24 预热批 + 24 计时批，轮换 W20 / W21 / v133）中，W21 相对 W20 的 7 项热执行中位数变化全部位于 **`[-5.44%, +0.99%]`** 区间内：`moon-cel-gc` `+0.09%`、`moon-cel-linear` `+0.66%`、`mooncalc` `+0.99%`、`a3dfm` `-5.44%`、`moonflac` `+0.21%`、`kernel-wasm` `-0.24%`、`kernel-wasmgc` `-1.49%`。完整三档运行数据与 6 进程消融表见 [W21 V8 运行数据](docs/known-gaps.md#w21-v8-runtime) · [运行脚本](demo/benchmark_runtime.mjs)

以下为 W14 的 Wasm 执行历史数据，和上表优化器 CLI 的耗时分别测量。

[Node/V8 计算负载](demo/benchmark_kernels.mjs)每批调用 1,024 次，输入在 4,096 至 4,127 间循环，每版预热 6 批，再按六种顺序轮换 18 批。逐次核对结果，计时排除编译、实例化和核对。下表取 4 个独立进程共 72 批的中位数。[分次结果](docs/known-gaps.md#w14-v8-execution)

| 后端 | 计算负载 | 原件 ms | W13 -O2 ms | W14 -O2 ms | 较原件 | 较 W13 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| wasm | `sum_weighted` | 8.384 | 8.644 | 8.621 | +2.82% | -0.26% |
| wasmgc | `gc_point_score` | 51.917 | 52.056 | 51.283 | -1.22% | -1.49% |

两项相对 W13 的合并中位数分别下降 0.26% 和 1.49%。与未优化原件相比，线性慢 2.82%，GC 快 1.22%。分次结果有升有降，无法排除运行退化。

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

优化器运行回归覆盖其中 **114/114 套，0 失败**。`core/imports.wast` 中包括第 137 行在内的 93 条链接失败断言全部通过。`wasm-tools 1.264.0` 验证了 1,422 个模块的回编和 `-Oz --converge` 产物，纯 MoonBit 验证器也通过了这 1,422 个优化产物。Node.js 24.14.1 的 V8 验证了其中 1,421 个。优化前后对拍有 **17,093 条返回、709 条 trap、150 条链接失败**一致，另有 9 项模块或动作检查受 JS 宿主限制跳过。W21 总大小由 219,924 B 降至 176,427 B（减小 19.78%，较 W20 再减 353 B）。运行回归按 JS 可观察类别比较引用结果，官方脚本的覆盖范围之外还有栈耗尽和通用异常载荷断言。 [验证脚本](demo/verify_spec.py)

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

W19 本地构建产物通过五项 Node 烟测和九项无头 Playwright 交互回归。Edge 159.0.4402.55 下四份 Core Wasm 和 WasmGC 样本通过浏览器与 MoonBit 双重验证。回归还覆盖 WAT 反汇编、汇编、双引擎执行、组件上传及截断诊断。嵌套组件在 `-Oz` 下由 204 B 减至 153 B，内嵌 WasmGC 模块由 94 B 减至 44 B，下载后验证通过。控制台错误、页面异常、请求失败和非 200 HTTP 响应均为零。 [本地复现](docs/JUDGING.md#本地构建产物无头-playwright-实测)

### 6. Component Model 对拍

W24 对历史组和[四件上游样本](docs/external-corpus.md#w24)执行完整组件。用 `python demo/benchmark_component.py` 比较双方输出，再按 [W25 提交中的 W24 流程](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/JUDGING.md#w24)采集数据。样本数以[修订说明](docs/JUDGING.md#w24)为准。重放 W25 回执还需补齐 Wasmtime 与同输入报告，再运行 `python demo/generate_verification_receipt.py --check`。以下各节保留当时的测试范围。

#### W22 真实多模块 Component 实测

`wave2/w22-real-components` 的成果已纳入 `0.13.0` 发布。六份组件共 2,381,606 B，含 8 个 Linear、4 个 WasmGC 模块。表中输出计整个组件，净省等于输入和输出分别执行 `wasm-tools strip --all` 后的字节差，含段长变化。去元数据输入合计 2,379,869 B。

| Component | 输入 B | -O1 输出 / 净省 B | -O2 输出 / 净省 B | -Oz 输出 / 净省 B |
| --- | ---: | ---: | ---: | ---: |
| Linear kernel + fib adapter | 10,561 | 9,374 / 1,187 | 7,836 / 2,593 | 7,563 / 2,866 |
| Self library + nested GC kernel | 211,058 | 175,266 / 35,792 | 157,478 / 53,352 | 148,727 / 62,103 |
| WASI CLI + host shim | 421,942 | 337,334 / 84,608 | 310,785 / 111,022 | 273,468 / 148,339 |
| moon-tla CLI + host shim | 825,355 | 650,241 / 175,114 | 614,674 / 210,549 | 524,369 / 300,854 |
| moon-zk CLI + host shim | 539,529 | 436,207 / 103,322 | 407,037 / 132,361 | 350,475 / 188,923 |
| moon-tla + moon-zk GC probes | 373,161 | 310,802 / 62,359 | 285,432 / 87,486 | 267,946 / 104,972 |

前三行由 [CI 脚本](demo/verify_component.py) 用仓库的四份 Apache-2.0 夹具现场组装。保留原有 6 个正例和 10 个负例，9 个正例的 27 份输出全部通过 `wasm-tools validate --features all`，WIT 文本逐份一致。三份新组件的每个应用模块在三档下剥离元数据后都缩小了。CLI 主模块保留元数据时由 419,023 B 减至 334,415 B。

[规范中的 component-name](https://github.com/WebAssembly/component-model/blob/main/design/mvp/Binary.md#name-section) 按组件内的声明类别和索引命名。只替换内嵌模块的内容时，这些索引保持不变。W22 的 `-O1` 原样保留该段，遇到未知组件自定义段仍跳过所在子树。文本和 JSON 报告保留输入偏移，增加分类计数、Core 前后字节合计和各模块净省字节。

后三行取自本机 `demo/out/corpus/` 的 moon-tla 与 moon-zk。使用 [W10 哈希清单](demo/w10-inputs.json) 核对八份原件，运行 `moon build --target native --release cmd/main`，将 wasm-tools 和 Binaryen v133 加入 PATH，再运行 `python demo/verify_component.py` 和 `python demo/benchmark_component.py`。后者独立于 CI，产物与报告留在忽略目录。

| 档位 | 路径 | 输出 B | 总省 B | 缩减 | 去元数据净省 B | 首次 ms | 轮换 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | opt-component | 1,919,224 | 462,382 | 19.41% | 462,382 | 3,734.7 | 3,491.9 |
| -O1 | 拆包 + v133 + 重打包 | 1,990,793 | 390,813 | 16.41% | 390,388 | 2,830.2 | 2,518.9 |
| -O2 | opt-component | 1,783,242 | 598,364 | 25.12% | 597,363 | 8,013.3 | 8,314.6 |
| -O2 | 拆包 + v133 + 重打包 | 1,830,674 | 550,932 | 23.13% | 550,507 | 6,619.6 | 7,083.6 |
| -Oz | opt-component | 1,572,548 | 809,058 | 33.97% | 808,057 | 11,948.6 | 12,745.8 |
| -Oz | 拆包 + v133 + 重打包 | 1,714,947 | 666,659 | 27.99% | 666,234 | 9,853.0 | 9,401.8 |

Windows x64，MoonBit CLI `0.1.20261126`，wasm-tools 1.227.1，Node 24.14.1。v133 直接读六份组件均在偏移 8 拒绝输入。表中 v133 路径计入 Python 拆包、逐模块启动 wasm-opt、重算嵌套段长和写回。首次与后续三轮均启动新进程，轮换列为逐文件中位数之和。最终构建三档的总输出均更小，轮换耗时均更长。前一次构建复测的字节数相同，耗时排名相反，不能据此推断稳定的速度优势。运行检查覆盖提取出的 Core，CLI 的宿主适配仅供测试。[逐文件对照和边界](docs/known-gaps.md#w22-component-benchmarks)

#### W19 合成夹具历史基线

[组件对拍](demo/verify_component.py) 用 wasm-tools 1.264.0 的 `parse`、`component embed` 和 `component new` 生成 6 个正例。三档共 18 份产物全部通过 `wasm-tools validate --features component-model`，`wasm-tools component wit` 文本逐份相同。脚本另核对段原文、模块边界、Node 中的导入与导出调用结果。10 个负例全部被检查器和优化器拒绝。表中计整个组件。

| Fixture | Input B | -O1 B | -O2 B | -Oz B |
| --- | ---: | ---: | ---: | ---: |
| minimal | 268 | 268 | 219 | 219 |
| interfaces | 1450 | 1450 | 1209 | 1209 |
| nested | 393 | 393 | 334 | 334 |
| qualified | 561 | 561 | 512 | 512 |
| arithmetic | 133 | 116 | 108 | 108 |
| gc-nested | 204 | 187 | 157 | 153 |

前四份含 `component-name`，`-O1` 保留自定义段并跳过改写。新增两份在优化前先剥离自定义段，分别执行多函数整数运算和嵌套 WasmGC 结构体运算，三档均有实际代码缩减。`gc-nested` 在 `-Oz` 下内嵌模块减少 50 B，子组件段长度跨过 128 的边界又省 1 B。[校验边界](docs/known-gaps.md#component-model)

### 7. 纯 MoonBit 执行对拍

W19 复跑了解释器回归，逐套检查官方快照 `4be0857b2e017869ed4c1e7e834a08bdada5caf8` 的 **266 套** WAST。256 套执行了模块或脚本指令，其中 231 套跑了执行断言。**58,007 条通过，70 条跳过，0 失败**。58,005 条同时符合规范和 Node.js V8，另 2 条按规范确认了数组和元素段同时越界时的陷阱优先级。模块定义、实例化成功、注册和普通调用单独计数。

原 78 套从 19,716 条通过增至 21,172 条，原有 1,448 条跳过清零，并新增 8 条链接失败断言。全量剩余的 70 条都依赖 wasm-tools 1.264.0 无法转换的旧版异常模块，分布在 `rethrow.wast`（12）、`throw.wast`（7）、`try_catch.wast`（31）、`try_delegate.wast`（20）。

`run --session FILE` 按顺序读取 JSON 数组，自动安装 `spectest`。下例先注册提供方，再实例化使用方。每条指令返回一个结果或陷阱，[对拍脚本](demo/verify_interp.py) 负责按 WAST 核对返回位型和陷阱类别。

```json
[
  {"type":"module","path":"provider.wasm","name":"A"},
  {"type":"register","module":"A","as":"lib"},
  {"type":"module","path":"client.wasm"},
  {"type":"assert_return","func":"read","args":[]}
]
```

两份真实内核分别通过 32 次调用，WasmGC 自举库通过 5 个种子校验和。540 个合成模块的 8,640 次调用均在解释器和 Node.js 下保持优化前后结果一致，其中 575 次是 trap。 [跳过原因与执行边界](docs/known-gaps.md#reference-interpreter)

### 8. 优化前后等价自验证

仓库源码中的 [`verify_equiv`](equiv.mbt) 和 CLI `verify-equiv` 只调用 MoonBit 实现。先解码、静态验证原件，在新实例上执行非空调用序列。每个档位都从原件独立优化，重新解码并验证实际输出，再用独立实例重放相同序列。一次重放内保留内存、表和全局状态。

```moonbit
let actions : Array[Json] = [
  { "func": "fib", "args": [{ "type": "i32", "value": "10" }] },
]
let report = @moon-wasm-opt.verify_equiv(raw_wasm_bytes, actions)
assert_true(report.ok)
```

默认比较 `-O1`、`-O2`、`-Oz`。可用 `levels=[O1, Oz]` 选档，用 `compare_wasm_bytes(original, candidate, actions)` 核对已有产物。`before` 和每个 `checks[i].after` 按调用顺序列出结果，`mismatches` 给出从零开始的未通过位置。整数、浮点和向量按位比较，多值按顺序比较，另支持空引用、i31 和同类 guest trap。参数错误、执行预算耗尽和不透明引用均不能通过。无法解析的宿主导入、实例化失败和静态验证失败会抛错。

[真实二进制单测](cmd/main/equiv_wbtest.mbt)对线性和 GC kernel 各调用 32 次，覆盖分支、数组、结构体、NaN 和负零，再用 5 个种子调用 GC 自举库的 `self_opt_checksum`。三档合计 **207/207** 项一致。W16 还曾将原生 CLI 进程的 `PATH` 置空，同一批核验也全部通过。[根库单测](equiv_test.mbt)另覆盖陷阱后的状态读取、多值、错配和拒绝条件。该结果只涵盖指定观测，不能推断任意输入等价、对象身份一致或全部副作用相同。依赖 WASI 或 JS 导入的应用继续使用宿主探针。

## 快速使用

### 1. 作为 MoonBit 核心库导入（支持 Wasm / WasmGC / JS / Native）

**0.13.0** 已在 [Mooncakes](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) 正式发布（涵盖 W21–W24 与 `moon 0.1.20261218` 兼容）。[0.13.0 发版回执](docs/release-verification.json) 记录了分发包校验值和四个目标的安装测试结果。

```powershell
moon add Sam-Hui-dot/moon-wasm-opt@0.13.0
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

两个验证 API 成功时返回 `Unit`，失败时抛出 `WasmError`。已有 `WasmModule` 时可调用 `validate_module(mod)`。二进制编码与段顺序通过 `validate_bytes(bytes)` 检查。

WAT API 提供 `parse_wat_module(source)`、`parse_wat_module_bytes(utf8)`、`wat_to_wasm(source)`、`print_wat_module(mod)` 和 `wasm_to_wat(bytes)`。解析失败抛出 `WatError::WatSyntax(line, column, message)`。可组合 `validate_module` 或 `validate_bytes` 做静态规范校验，再将模块交给优化器。

测试模块构造器接受显式 `UInt64` 种子和 `smith_config`。相同配置和种子生成相同的模块与字节，调用 `generate_test_module(seed, config~)` 可直接取得 AST，调用 `generate_test_wasm_bytes(seed, config~)` 可取得编码后的二进制。支持 `Core`、`Multivalue`、`Gc`、`Simd`。函数数上限包含导出的 `run(i32)`（1–64），嵌套深度上限为 0–16。辅助函数按索引降序调用，循环使用 1–8 次的独立计数器，每次调用都会初始化计算用的私有全局变量。部分种子和输入会触发整数除零 trap。

`optimize_component_bytes(bytes, config=opt_config())` 返回优化后的组件和 `ComponentOptReport`。递归报告按输入绝对偏移列出每个模块的原始和输出字节数、跳过原因及子组件。先验证整个输入，再逐个调用 `optimize_bytes`，始终禁用导入清理。候选模块必须更小、静态验证通过且导入导出名称、种类、类型签名一致。W26 在 `strip_custom` 模式递归删除组件级 `producers` 和 `component-name`，CLI 参数 `opt-component --keep-names` 或库配置 `keep_names=true` 保留后者。仅为变短的模块和子组件重写封装长度。其他组件段逐字节复制，其中私有的代码偏移可能失效。`-O1` 和 `--keep-custom` 保留组件自定义段，遇到不透明元数据会跳过对应子树。

组件的 `decode_component(bytes)` 与 `inspect_component(bytes)` 返回 `ComponentReport`。调用 `render_component_wit_summary(report)` 或 `render_component_markdown(report)` 输出接口或账单。也可用 `validate_component(bytes)` 检查组件结构和内嵌 Core，错误中的 `offset()`、`section()`、`message()` 可分别读取。

用 `instantiate_wasm_bytes(bytes)` 或 `instantiate_module(mod)` 实例化并执行 start，随后用 `invoke_export(instance, name, args)` 重用内存、表和全局状态。单次运行可调用 `run_wasm_bytes(bytes, name, args)`。参数和多值结果使用 `InterpValue`，浮点变体保存原始 IEEE-754 位。用 `resolve=` 提供函数回调或全局值，或用 `limits=` 调整燃料、调用深度和内存、表及数组预算。

### 2. CLI 命令

```powershell
# 汇编 WAT，并在写出前验证二进制
moon run --target native cmd/main -- parse input.wat --out demo/out/input.wasm --validate

# 输出可重新汇编的完整模块
moon run --target native cmd/main -- print demo/out/input.wasm --out demo/out/input.wat

# 静态验证单个模块，输出 JSON 诊断
moon run --target native cmd/main -- validate demo/fixtures/moonbit-kernel-wasmgc.wasm --format json

# 查看组件、WIT 风格接口和内嵌模块校验结果
moon run --target native cmd/main -- opt-component app.wasm --out app.opt.wasm -Oz --report-format json
moon run --target native cmd/main -- component inspect app.wasm --format json
moon run --target native cmd/main -- component wit app.wasm
moon run --target native cmd/main -- component validate app.wasm --format json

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

# 直接执行导出，或用同一解释器对照 -Oz 前后的返回值及 trap
moon run --target native cmd/main -- run demo/fixtures/moonbit-kernel-wasm.wasm --func fib --args '[{"type":"i32","value":"25"}]' --fuel 50000000 --format json
moon run --target native cmd/main -- run demo/fixtures/moonbit-kernel-wasm.wasm --func fib --args '[{"type":"i32","value":"25"}]' --optimize

# W16 源码默认核验三个档位，追加 -O1 可单独核验快速档
moon run --target native cmd/main -- verify-equiv demo/fixtures/moonbit-kernel-wasmgc.wasm --func fib --args '[{"type":"i32","value":"25"}]'

# 对比两个 .wasm 的体积与函数变化
moon run --target native cmd/main -- diff demo/fixtures/moonbit-kernel-wasm.wasm demo/out/opt-moonbit-kernel-wasm.wasm --format md
```

`validate` 默认输出文本。`--format json` 返回 `ok`、`file` 和 `error`。接受返回退出码 `0`，拒绝或读取失败返回 `1`。浏览器工作台在本地并列验证输入和优化后的输出，并展示 MoonBit 诊断。

`run` 默认返回 JSON。整数参数接受十进制字符串，`f32` / `f64` 接受原始无符号位字符串。结果以同样的位字符串输出，保留 NaN 载荷和负零。`--script calls.json` 在同一实例上依次执行 action，例如 `[{"func":"fib","args":[{"type":"i32","value":"10"}]},{"global":"counter"}]`。`--compare PATH` 对照已有优化产物。`--optimize` 和 `--compare` 返回逐项结果和一致标志，支持标量、向量、空引用、i31 与 guest trap。燃料和调用栈限制可用 `--fuel N`、`--max-depth N` 调整。

`verify-equiv` 也接受 `--script FILE`、`--fuel N`、`--max-depth N`。所有选中档位一致时退出码为 0，结果不一致或观测不可比时为 1，输入或静态验证错误为 2。

工作台的 **Run a Core Wasm export** 可选择 MoonBit 解释器或浏览器 WebAssembly，在输入或优化后的模块上执行导出。两个入口都在 Worker 中运行。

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

# 全量复现，覆盖 266 套 WAST、Node.js、真实内核和 540 个合成模块
python -u demo/verify_interp.py --spec-dir /path/to/WebAssembly/spec
# CI 保留全部官方套件，合成模块每类取 10 个
python demo/verify_interp.py --spec-dir .spec-oracle --cases-per-profile 10 --jobs 4

# 使用 PATH 中的 wasm-tools 和 Node.js，执行四档优化和 WAT 属性对拍
python demo/verify_property.py

# 用 wasm-tools 生成 Component 样本并对拍
python demo/verify_component.py

# 复现本机三档基准，wasm-opt 在 PATH 中时加入 Binaryen
python demo/benchmark.py --repeat 5

# 当前源码构建与三档验证，默认写入 demo/out/corpus-current，另需 Git、moon 和三个同级项目源码
python demo/verify_corpus.py --repeat 5

# 历史复验需另备 W10 的六份同级项目二进制与 inputs.json，默认从 demo/out/corpus 读取
python demo/verify_corpus.py --reuse --repeat 1 --baseline-cli /path/to/w18/main --out demo/out/w19/corpus.json

# 单独轮换计时，--preset 可选 O1、O2、Oz。每档使用新的报告路径。
foreach ($level in 'O1', 'O2', 'Oz') {
  python demo/benchmark_rotating.py --baseline-cli /path/to/w18/main --current-cli /path/to/w19/main --preset $level --repeat 3 --out "demo/out/w19/$level.json"
}

# W19 外部八份。首次允许下载，后续可省略 --download
python demo/verify_external.py --community --download --baseline-cli /path/to/w18/main --repeat 3 --out demo/out/w19/external.json
$env:MOON_BASELINE_CLI = "/path/to/w18/main"
node demo/benchmark_runtime.mjs demo/out/w11-external > demo/out/w19/runtime.json
Remove-Item Env:MOON_BASELINE_CLI

# 对照原件、W13 与 W14 两个后端的执行耗时
node demo/benchmark_kernels.mjs /path/to/w13/main /path/to/w14/main

# V8 逐位对比六种数组字面量的 192 次读取
python demo/verify_array_literals.py

# 提供从 7d244da 构建的 native release CLI，生成 W4 消融报告
python demo/profile_w4.py --baseline-cli /path/to/7d244da/main
```

两种语料验证模式都需要本项目的 native release CLI、wasm-opt v133、wasm-tools、Node 和 moonrun。固定的自举 CLI 使用 MoonBit 文件系统和异步宿主接口，需要 moonrun。仅构建时可传 `--build-only`，无需验证工具和运行夹具。新构建请用 `--corpus-dir` 指向新目录或空目录。报告只写新文件，复跑请换一个 `--out` 路径，避免覆盖已有结果。

`--reuse` 核对 [W10 清单](demo/w10-inputs.json)中的十份 Wasm 哈希和项目来源。运行对拍还要从 `--projects-dir`（默认为本仓库的上级目录）读取以下六份文件。复验时只需保留相对路径，无需三个完整仓库。

- `moon-tla/demo/specs/` 下的 `MutexPeterson.tla`、`MutexPeterson.cfg`
- `moon-zk/demo/fixtures/snarkjs_external/` 下的 `verification_key.json`、`public.json`、`proof.json`
- `moon-pprof/demo/fixtures/baseline-cpu.pb.gz`

报告的 `runtime_fixture_sha256` 记录本次对拍实际使用的六份文件的哈希。W10 未记录这些哈希，无法据此确认当时的运行夹具与本次完全相同。

构建 W10 时 moon-zk 有未提交改动，仅检出该提交无法保证重建相同字节。新构建的报告标记为 `fresh-build`，历史输入标记为 `w10-reuse`。三档验证按优化器分组计时，表中数据来自单独的轮换脚本。

浏览器回归默认使用本机 Edge。Node.js 可通过 `NODE_PATH` 复用已有的 `playwright`，也可从 `demo/out/playwright/node_modules` 加载局部安装的包。生成动图另需 Python Pillow 10.1 或更新版本。[命令](docs/JUDGING.md#本地构建产物无头-playwright-实测)

## License & Third-Party Notices

- Project license: [Apache-2.0](LICENSE)
- Upstream & compiled artifact notices (`moonbitlang/core` Apache-2.0 §4(d) & embedded BSD-3-Clause (Golang, V8), BSD-2-Clause (FreeBSD), MIT (musl), and Sun fdlibm notices for `demo/fixtures/*.wasm` and `docs/moon-wasm-opt.js`): see [NOTICE](NOTICE), [demo/fixtures/NOTICE](demo/fixtures/NOTICE), [docs/NOTICE](docs/NOTICE), and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
