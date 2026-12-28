# W26 · moon-wasm-opt 与 mizchi/wite 同输入对照

本次比较回答两个问题。输入同一份二进制后，输出能否通过独立校验并复现指定行为？在双方都通过的输入上，完整文件相差多少字节？[逐件 JSON](wite-results.json)记录输入和输出 SHA-256、字节数、构建与验证退出码、运行结果和失败摘要。[Wasmtime 用例与拆装数据](w26.md)单列。

## 覆盖和结果

Windows x64，moon 0.1.20261218、moonc v1.0.0-rc3+59b6157b9、Node 24.14.1、jco 1.44.0、wasm-tools 1.227.1、Wasmtime 52.0.1、Binaryen v133。moon-wasm-opt 使用本分支的 native release CLI。[mizchi/wite 0.11.4](https://github.com/mizchi/wite/tree/558b6c5b3f3dbd4e6500b758d0c04566f8ac6353) 使用同一编译器的 JS release 目标。该提交的默认目标为 JS。W25 曾试原生构建，rc3 在 `src/deps/deps_ffi_native.mbt:43` 报 4139，链式 push 返回的数组未显式丢弃。未修改上游源码。两种 CLI 的运行宿主不同，本轮不比较耗时。Go CLI 和 Rust cat 为上游 wazero 程序，按同一方法包装为 WASI 0.2 命令后分别送入双方。

表中依次为**生成文件数 / 静态通过数 / 静态与执行均通过数**。同一格列出多档时，各档独立得到相同计数。控制样本用于检查基本能力，不和真实应用合并计算体积胜率。

| 输入组 | 件数 | moon O2、Oz 各档 | wite O2 | wite Oz、Oz --converge 各档 | v133 O2、Oz 各档 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 固定核心 | 10 | 10/10/10 | 5/0/0 | 5/0/0 | 10/10/8 |
| 外部应用 | 8 | 8/8/8 | 2/0/0 | 2/0/0 | 8/8/8 |
| 历史多模块组件 | 6 | 6/6/6 | 4/1/1 | 4/0/0 | 见拆装对照 |
| jco 上游组件 | 4 | 4/4/4 | 3/3/3 | 3/3/1 | 见拆装对照 |
| WASI 命令 | 5 | 5/5/5 | 4/4/0 | 4/4/0 | 拆装 5/5/5 |
| 小型组件控制 | 7 | 7/7/7 | 7/7/7 | 7/7/7 | 未测 |

- **核心**。18 件原件共 5,952,053 B，moon O2 为 4,452,365 B，Oz 为 4,012,783 B。wite 各档均有 11 件在 coalesce-locals 报不支持的 type form 78 或 80，构建退出 1。其余 7 件构建退出 0，wasm-tools 退出 1，报告类型索引越界或栈类型不匹配。没有双方都通过的核心样本，因此不给出两者的核心压缩率差。结论限于本次选择的 MoonBit 编译产物。
- **组件**。O2 共同通过 11 件，合计 moon 165,924 B、wite 245,510 B，逐件为 10 小、1 平。Oz 共同通过 8 件，合计 60,383 B 和 113,244 B，7 小、1 平。两组交集不同，不可由此比较 O2 与 Oz 的收益。七件小型控制全部通过，仅 arithmetic 同字节数。wite 的 Oz 和显式收敛档在此次样本上表现相同。
- **运行差异**。wite O2 在 strings、lists、resources 上通过，Oz 在 lists 上通过。另两件 Oz 通过静态验证，jco 执行时在间接调用处报空函数或签名不匹配。adder 与 wasi-cli-command 在构建时报告 DCE 函数索引重映射失败。wasi-context 和 wasi-filter 生成的文件通过静态校验，但首个成功用例在 O2、Oz 分别返回 1、3，预期为 0。新增的两件上游命令也均通过静态校验。wazero-cli 加法用例在 O2、Oz 分别返回 1、3，wazero-cat 二进制读取用例均返回 3，预期为 0。这里只记录观测，未定位具体变换。
- **Binaryen**。两件 kernel 在两档下的 32 次调用和 NaN 检查一致，重复导出的函数对象身份变化，按同一严格标准记为运行不符。其余 16 件共同通过，O2 合计 moon 4,440,489 B、v133 4,583,474 B。v133 在 moon-zk-wasm-gc 小 49 B。Oz 合计分别为 4,001,152 B 和 4,333,188 B。组件的拆装成本和体积另见 [W26 轮换](w26.md)。
- **元数据**。主表统一使用常规预设。moon 的两档默认输出均删除了 engine.wasm 的 license 自定义段。执行结果相同，许可段另记 †。沿用 W24 的 `--keep-custom` 补测后，O2 为 285,667 B，Oz 为 253,993 B，许可段 SHA-256 与原件一致。分发时须单独处理适用的许可与署名要求。

## 能力边界

| 维度 | moon-wasm-opt | mizchi/wite |
| --- | --- | --- |
| 构建工作流 | 处理已有二进制，提供 CLI、库和浏览器工作台 | [上游文档](https://github.com/mizchi/wite/blob/558b6c5b3f3dbd4e6500b758d0c04566f8ac6353/README.md)列出 WAC 组合、依赖管理、构建配置、分析、profiling 和带热重载的 wite dev |
| 接口 | 组件结构、内嵌核心、导入导出 ABI 保护和 WIT 风格摘要，未实现完整组件子类型与资源生命周期验证 | build 支持 --interface 和 --world 对照指定 WIT。这些项目级功能未在本表运行 |
| 优化 | 线性内存数据与指令优化、内联、DCE、GC 类型压缩及结构体优化。[组件实现](../component_opt.mbt)递归处理各内嵌模块，检查公开 ABI，保留跨模块连接。未实现跨模块函数内联 | 组件感知的构建、DCE、局部变量合并、内联及收敛等。实际兼容性随输入和参数变化 |
| 嵌入与验证 | 根库仅依赖 moonbitlang/core，CLI 另用官方 async 0.22.4。W26 固定 [WebAssembly/spec](https://github.com/WebAssembly/spec/tree/4be0857b2e017869ed4c1e7e834a08bdada5caf8) 的自研解释器回归为 58,007 通过、70 跳过、0 失败，详见[回执](verification-receipt.json) | 有 MoonBit 库 API，固定提交的 [moon.mod](https://github.com/mizchi/wite/blob/558b6c5b3f3dbd4e6500b758d0c04566f8ac6353/moon.mod) 声明 async、x、mwac、wit 等依赖。未评估其自身测试覆盖 |

指定行为通过不代表所有输入或宿主上的等价证明。历史 wasi-cli、moon-tla、moon-zk 使用原占位宿主，jco 只核对预期陷阱。真正的 WASI 命令另列。各档从同一原件独立开始，不把任何工具的输出作为另一工具的输入。表中保留失败文件的字节数，不把它们计入共同通过的大小合计。

## 复现

1. 按 [W24](JUDGING.md#w24) 准备工具、`demo/out/corpus` 的 W10 二进制及 inputs.json、同级 moon-tla、moon-zk、moon-pprof 的 CLI 数据和 [八份外部输入](external-corpus.md)（`demo/out/w17/inputs`）。W10 含历史本地改动，重新编译未必能复原，脚本拒绝哈希不符的输入。jco 与适配器首次使用需联网。
2. 执行以下命令。最后一条默认在系统临时目录取固定提交并构建，退出后清理。也可以传 `--wite-dir` 指向仓库外的干净固定提交，另有 `--projects-dir`、`--corpus-dir`、`--external-dir`。CI 无需构建 wite。

```powershell
$env:MOON_WORK = "off"
moon build --target native --release --deny-warn cmd/main
python demo/verify_wasi_wasmtime.py
python demo/compare_wite.py
```

[脚本](../demo/compare_wite.py)在临时目录内执行的上游构建等价于以下命令。

```sh
git init
git fetch --depth=1 https://github.com/mizchi/wite.git 558b6c5b3f3dbd4e6500b758d0c04566f8ac6353
git checkout --detach FETCH_HEAD
moon build --target js --release src/cmd/wite
node _build/js/release/build/cmd/wite/wite.js build INPUT -Oz --converge --out OUTPUT
```

各工具分别使用 `opt` 或 `opt-component`、`wite build`、`wasm-opt`。Binaryen 使用 `--all-features --disable-custom-descriptors --disable-compact-imports`。对每个输出尝试 `wasm-tools validate --features all` 和运行探针，即使静态失败也尝试加载。核心复用 V8 导出、NaN、函数身份、应用逻辑和 moonrun CLI 探针。非命令组件用 jco 同步实例化，比较结果、回调和资源析构。命令通过 Wasmtime 子进程核对退出码及两路原始输出。每次优化进程的超时为 180 秒。原始报告、可分享 JSON 和表格分别写入 `demo/out/wite-results.json`、`wite-public.json` 和 `wite-results.md`。回执校验发布的 JSON 与下表。B、V、R 分别标记未生成有效候选文件、静态失败和静态通过后运行不符。

## Core

| 输入 | 原件（字节） | moon-O2 | moon-Oz | wite-O2 | wite-Oz | wite-Oz-converge | binaryen-O2 | binaryen-Oz |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| moonbit-kernel-wasm.wasm | 10285 | 7581 | 7316 | 10029 V | 9864 V | 9864 V | 7106 R | 6928 R |
| moonbit-kernel-wasmgc.wasm | 5988 | 4295 | 4315 | — B | — B | — B | 4282 R | 4180 R |
| moonbit-self-cli-wasm.wasm | 419023 | 307703 | 270509 | 401716 V | 376883 V | 376883 V | 314985 | 287204 |
| moonbit-self-lib-wasmgc.wasm | 204727 | 152025 | 144019 | — B | — B | — B | 154365 | 150256 |
| moon-tla-wasm.wasm | 822436 | 610247 | 520618 | 785140 V | 748845 V | 748845 V | 636485 | 593526 |
| moon-tla-wasm-gc.wasm | 353022 | 266206 | 250143 | — B | — B | — B | 274549 | 267744 |
| moon-zk-wasm.wasm | 536404 | 403465 | 347217 | 525398 V | 506216 V | 506216 V | 414762 | 381247 |
| moon-zk-wasm-gc.wasm | 19909 | 15141 | 14327 | — B | — B | — B | 15092 | 14814 |
| moon-pprof-wasm.wasm | 639246 | 470489 | 412376 | 614470 V | 581435 V | 581435 V | 478382 | 443862 |
| moon-pprof-wasm-gc.wasm | 183640 | 133135 | 125689 | — B | — B | — B | 149127 | 144477 |
| moon_cel_arena_gc.wasm | 484793 | 365542 | 342337 | — B | — B | — B | 382007 | 369173 |
| moon_cel_arena_wasm.wasm | 647344 | 485086 | 421313 | 641570 V | 623469 V | 623469 V | 498732 | 454582 |
| playground.wasm | 270687 | 207847 | 198287 | — B | — B | — B | 209663 | 204029 |
| engine.wasm | 413980 | 283445 † | 247804 † | 406910 V | 404380 V | 404380 V | 293911 | 282505 |
| web.wasm | 737603 | 577132 | 553319 | — B | — B | — B | 597462 | 580829 |
| browser.wasm | 66766 | 52833 | 49460 | — B | — B | — B | 53364 | 51690 |
| recalc.wasm | 85183 | 67163 | 63405 | — B | — B | — B | 67212 | 64974 |
| moonjls.wasm | 51017 | 43030 | 40329 | — B | — B | — B | 43376 | 42276 |

## Component

| 输入 | 原件（字节） | moon-O2 | moon-Oz | wite-O2 | wite-Oz | wite-Oz-converge |
|---|---:|---:|---:|---:|---:|---:|
| linear | 10561 | 7719 | 7454 | 10561 | 10107 V | 10107 V |
| self-gc | 211058 | 156484 | 148498 | — B | — B | — B |
| wasi-cli | 421942 | 310495 | 273301 | 404635 V | 379486 V | 379486 V |
| moon-tla | 825355 | 613039 | 523410 | 788059 V | 751520 V | 751520 V |
| moon-zk | 539529 | 406463 | 350215 | 528523 V | 509091 V | 509091 V |
| pair-gc | 373161 | 281471 | 264594 | — B | — B | — B |
| adder | 14474 | 12456 | 11735 | — B | — B | — B |
| strings | 60692 | 43395 | 39452 | 52102 | 51753 R | 51753 R |
| lists | 131386 | 64368 | 58445 | 114380 | 110484 | 110484 |
| resources | 75851 | 48500 | 44379 | 65676 | 65198 R | 65198 R |
| wasi-cli-command | 423520 | 311746 | 274552 | — B | — B | — B |
| wasi-context | 18811 | 12697 | 12289 | 14184 R | 14143 R | 14143 R |
| wasi-filter | 18499 | 12198 | 12155 | 13597 R | 13558 R | 13558 R |
| wazero-cli | 141466 | 128145 | 124540 | 128749 R | 128707 R | 128707 R |
| wazero-cat | 116470 | 84111 | 80231 | 89657 R | 87133 R | 87133 R |
| minimal | 196 | 98 | 98 | 196 | 196 | 196 |
| interfaces | 1005 | 721 | 721 | 1005 | 980 | 980 |
| nested | 393 | 171 | 171 | 393 | 393 | 393 |
| qualified | 343 | 245 | 245 | 343 | 337 | 337 |
| arithmetic | 133 | 108 | 108 | 108 | 108 | 108 |
| gc-nested | 204 | 157 | 153 | 204 | 204 | 204 |
| abi | 579 | 442 | 442 | 542 | 542 | 542 |

B 构建失败 · V 静态校验失败 · R 运行不符 · † 许可段变化或缺失
