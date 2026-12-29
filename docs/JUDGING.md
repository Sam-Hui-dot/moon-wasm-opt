# moon-wasm-opt · 12 月验收评审导览

**0.13.0** 已在 Mooncakes 正式发布（涵盖 W21–W24 与 `moon 0.1.20261218` 兼容）。可先在 [Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) 选择内置示例，查看优化前后的双重验证结果和各段字节数。

## W26

[逐项实测与复现](w26.md) · [WASI 逐段字节差](wasi-sections.md) · [wite 同输入对照](wite-comparison.md) · [回执](verification-receipt.json)

本轮将同一 Native Release CLI 用于三档轮换、规范、jco 与 Wasmtime。W25 二进制仅作同期对照。W25 与更早章节保留当时的历史结果，复现当前回执请使用 W26 的命令。

## W25

### 原生 WASI 0.2 命令

[验证脚本](../demo/verify_wasi_wasmtime.py)在独立的 Wasmtime 52.0.1 进程内执行完整组件。Windows x64、wasm-tools 1.227.1 下的完整文件字节数如下。前三列优化结果分别由一次 `opt-component` 生成。后三列使用[同一拆装器](../demo/benchmark_component.py)逐个调用 Binaryen v133，重写包含它们的段长度。

| 输入 | 原件 | 整包 O1 | 整包 O2 | 整包 Oz | 拆装 O1 | 拆装 O2 | 拆装 Oz |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [wasi-cli-command](../demo/wasi-cli.wat) | 423520 | 338864 | 312032 | 274838 | 343364 | 319125 | 291335 |
| [wasi-context](../demo/wasi-context.wat) | 18811 | 18573 | 12746 | 12338 | 12970 | 12826 | 12719 |
| [wasi-filter](../demo/wasi-filter.wat) | 18499 | 18418 | 12247 | 12204 | 12459 | 12315 | 12232 |
| 三个命令合计 | 460830 | 375855 | 337025 | 299380 | 368793 | 344266 | 316286 |
| 历史 wasi-cli（陷阱对照） | 421942 | 337289 | 310608 | 273414 | 341899 | 317660 | 289879 |

每个版本都运行 `component validate`、每个内嵌核心的 `validate` 和 `wasm-tools validate --features all`，再检查 WIT 与原件相同。28 个文件全部通过。三个命令的每个用例预先指定期望值，再把实际 stdout、stderr 原始字节和退出码与原件逐一比对。共 40 次原件及整包执行、30 次拆装执行，全部匹配。每个用例的输出长度、SHA-256 和退出码见[回执](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/verification-receipt.json)中的 `wasi_wasmtime`。

| 命令 | 成功路径 | 失败路径 |
| --- | --- | --- |
| wasi-cli-command | 原样嵌入仓库的 MoonBit CLI 核心，用 WASI 参数、内存分配器、输出流和间接调用表连接宿主。`--help` 输出 479 B，退出 0。 | 未知命令和无参数均输出同一帮助文本，退出 1。WASI 0.2 的 `exit(result)` 把原始错误码 2 映射为失败。 |
| wasi-context | 宿主 `--env MODE=…` 及客户程序 `--arg VALUE`，覆盖空格和 UTF-8。stdout 逐行回显环境项和值，退出 0。 | 缺环境项或标志错误分别向 stderr 输出 `missing environment` 或 `expected --arg VALUE` 加换行，退出 1。 |
| wasi-filter | 逐块将 ASCII 小写转为大写。测试普通文本及含 NUL、0xff、CRLF 的 2400 B 输入，退出 0。 | 空输入向 stderr 写 `empty input` 加换行，退出 1。 |

后两件通过 `wasm-tools component new --adapt` 和[官方命令适配器](https://github.com/bytecodealliance/wasmtime/releases/tag/v52.0.1)生成，包含适配器、跳板、内存、canonical lift/lower。脚本下载后和复用时均核对 SHA-256。首件直接导出 `wasi:cli/run@0.2.0`，只实现串行 ASCII 参数读取、单缓冲区 stdout 和退出所需的宿主路径。未覆盖异步任务、文件访问、网络、并发和任意 Unicode CLI 参数。另两件使用 `wasi:cli/run@0.2.12`。Wasmtime 命令未授予目录访问权限。

历史 `wasi-cli` 仅导出普通 `run`。对原件和六个输出调用 `wasmtime run --invoke 'run()'`，Windows 7 次都返回 3、stdout 为空且报告 `unreachable`。按 [Wasmtime 的平台映射](https://github.com/bytecodealliance/wasmtime/blob/v52.0.1/src/commands/run.rs#L504-L515)，本机 WSL Ubuntu 下另用 Linux 版实测 7 次退出码均为 134。诊断中的函数号、偏移和文件名会变化，故只断言陷阱类别，不计入 70 次逐字节核验。真实 CLI 文件工作流仍由 W24 的 moonrun 与 Node 宿主覆盖。

### W25 复现与回执

以下命令使用 [W25 源码](https://github.com/Sam-Hui-dot/moon-wasm-opt/tree/34c5cba5a65783cf635e8e0eb8534884e1221b2e/)。在 PATH 放入固定版本 Wasmtime、Binaryen v133、wasm-tools 1.227.1，使用下节的 MoonBit 与 Node 环境。执行下列命令。第三步另需[同输入语料](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/wite-comparison.md#复现)，CI 只增加 Wasmtime 矩阵。Windows 另用 CI 同版 wasm-tools 1.264.0 通过了同样的命令检查。对这组产物逐件核对哈希后，用 WSL Ubuntu 的 Linux x86_64 Wasmtime 52.0.1 重放，70 次命令的两路输出和退出码均一致。组装工具不同会改变适配器和封装字节数。

```powershell
moon build --target native --release --deny-warn cmd/main
python demo/verify_wasi_wasmtime.py
python demo/compare_wite.py
python -m unittest discover -s demo
python demo/generate_verification_receipt.py --check
```

[同输入完整对照](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/wite-comparison.md)及[机器数据](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/wite-results.json)把构建、静态校验和运行分别记录。W25 没有修改优化器。重新构建的原生 CLI 哈希见 `tools.cli_sha256`，本轮组件、Wasmtime 及同输入报告都必须匹配它。旧的计时、规范与回归数据通过[历史回执](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/verification-receipt.json)的 `timing_and_spec` 绑定到 W24 原始源码和可执行文件。当复用 W24 数据时，生成器核对冻结提交的源码范围和原始报告摘要，再逐件匹配 W25 两档输出与旧协议下的哈希。保留许可段的附加测量用于对齐旧协议。未重新计时。

`--check` 是本地证据重放，需要原始报告和对应可执行文件。独立复跑可直接看 `demo/out/wasmtime-results.json`、`demo/out/wite-results.json` 和同名 Markdown。下节保留 W24 数据采集流程，最后的回执步骤在 W25 还需要本节新增报告。不同机器和重新链接产生的 SHA-256 可能不同。

## W24

[机器回执](https://github.com/Sam-Hui-dot/moon-wasm-opt/blob/34c5cba5a65783cf635e8e0eb8534884e1221b2e/docs/verification-receipt.json)记录源码提交、工具版本、原始报告摘要、三档对照和实际观测。核心库仅依赖 `moonbitlang/core`，CLI 工具使用官方 `moonbitlang/async`。组件验证单独安装 jco 1.44.0，`npm ci --ignore-scripts` 按 [lockfile](../demo/jco/package-lock.json) 校验包完整性，工具、下载和临时转译文件都在被忽略的 `demo/out/`。

### 完整组件执行

[验证脚本](../demo/verify_component.py)先比较原件与各档输出的 WIT、索引、嵌套边界和 Core 校验结果。[Node 驱动](../demo/component_runtime.mjs)把每个完整二进制交给 jco 的 `transpile`，让生成的实例化代码完成链接和 Canonical ABI 适配。每次创建新实例，按顺序调用并深比较返回值和回调记录。Node 24.14.1 下使用 wasm-tools 1.227.1 与 CI 同版 1.264.0 分别得到 14 个正例、10 个预期拒绝、56 次完整执行。

| 观测 | 原件、-O1、-O2、-Oz |
| --- | --- |
| 参数和返回 | `move({x:-7,y:8})` 返回 `{x:-4,y:11}`，`deny(12)` 走 result 错误分支，载荷 15。post-return 计数 2，最后的 fail 触发 unreachable。 |
| 降低到宿主的调用 | adjust 日志依次为 −7→−4、8→11、12→15、0→3，clock 返回 17。strings 调用 takeBasic 后取回 Unicode 字符串。 |
| 字符串和列表 | 含 NUL、非 BMP 字符、空列表、偏移视图和嵌套列表。调用前后已分配字节数相同。 |
| 资源 | X 的构造、写入、所有权转移和消费得到 10、7、10。借用两个 Z 后仍能读出 5 和 6，新对象为 11。析构计数从上游初值 1 开始，借用后 1，显式释放后 2，两个 `using` 离开作用域后 4。覆盖 resource.new、rep、drop 和 own、borrow。 |
| 组合 | Linear 适配器跨 Core 调用与嵌套 GC 子组件均算出 0、1、55、75025。自举库五个校验和与解释器一致。pair-gc 的四对结果见回执。 |
| 历史 CLI | wasi-cli、moon-tla、moon-zk 在原始占位宿主调用 run 均为 unreachable。真实 CLI 执行使用 moonrun，另有 Node WASI 与 MoonBit shim。 |

基准另对历史六件和[上游四件](external-corpus.md#w24)执行原件、双方三档共 70 次，和上表有重叠。拆装方案也必须通过结构、WIT 和完整执行对拍。首轮三次与平衡六次各自独立，另按 W23 加入 W22 做三方轮换，三轮共同产物须匹配 SHA-256。[计时、生态定位与限制](known-gaps.md#w24)

### 回执复现

以下为 W24 的 PowerShell 7 示例。回执要求属性测试每组 1,250 个样本、解释器每组 180 个样本。历史命令中的 20 和 10 仅用于快速检查。使用回执对应的已提交源码，PATH 中放 Node 24、npm、MoonBit、Python 3.12+、wasm-tools 1.227.1 和 Binaryen v133。先准备 W10 原件与 inputs.json、同级项目 CLI 测试数据和[八份外部原件](external-corpus.md)。令 `$base` 指向另行构建的 W22 `c4d256d` 原生 release CLI，`$spec` 指向 WebAssembly/spec 的 `4be0857b2e017869ed4c1e7e834a08bdada5caf8`，`$specTools` 为 wasm-tools 1.264.0 所在目录。固定语料的 JSON 报告要求新路径，重跑前先归档旧的 w24 报告。

```powershell
$env:MOON_WORK = "off"
$env:PYTHONUTF8 = "1"
$d = "$PWD/demo/out/w24"
New-Item -ItemType Directory -Force $d | Out-Null
$env:TMP = $env:TEMP = $d
& {
  moon info; "info $LASTEXITCODE"
  moon fmt --check; "fmt $LASTEXITCODE"
  foreach ($t in "wasm","wasm-gc","js","native") {
    moon check --deny-warn --target $t; "check $t $LASTEXITCODE"
    moon test --target $t; "test $t $LASTEXITCODE"
    moon test opt_w24_wbtest.mbt --target $t; "whitebox $t $LASTEXITCODE"
  }
  moon build --release --target native cmd/main; "build $LASTEXITCODE"
  python demo/build_web.py; "web $LASTEXITCODE"
  python demo/verify_array_literals.py; "array $LASTEXITCODE"
  python demo/verify_oracle.py; "oracle $LASTEXITCODE"
  python demo/verify_property.py --cases-per-profile 1250 --jobs 4; "property $LASTEXITCODE"
} *> "$d/gates.log"
$cli = (Resolve-Path _build/native/release/build/cmd/main/main.exe).Path
python demo/verify_external.py --community --inputs demo/out/w17/inputs --wasm-tools-version 1.227.1 --baseline-cli $base --repeat 3 --out "$d/external.json"
python demo/verify_corpus.py --reuse --repeat 1 --out "$d/fixed.json"
foreach ($p in "O1","O2","Oz") {
  python demo/benchmark_rotating.py --baseline-cli $base --current-cli $cli --preset $p --repeat 3 --out "$d/$p.json"
}
$env:MOON_BASELINE_CLI = $base
$env:MOON_HOT_PRESET = "-O2"
$env:MOON_HOT_BALANCED = "1"
node demo/benchmark_runtime.mjs --extended demo/out/w17/inputs > "$d/hot.json"
python demo/verify_component.py
python demo/benchmark_component.py
python demo/benchmark_component.py --repeat 6 --out "$d/balanced-components.json"
python demo/benchmark_component.py --baseline-cli $base --repeat 3 --out "$d/w23-protocol.json"
$oldPath = $env:PATH
$env:PATH = "$specTools;$oldPath"
python demo/verify_spec.py --spec-dir $spec --jobs 12
python demo/verify_wat.py --spec-dir $spec --jobs 8
python demo/verify_interp.py --spec-dir $spec --cases-per-profile 180 --jobs 4
python demo/verify_component.py --out "$d/ci-component.json"
$env:PATH = $oldPath
python -m unittest discover -s demo
# 以下两步仅适用于 W24 原始源码和完整证据。W25 另需上节报告，W26 见文首。
python demo/generate_verification_receipt.py
python demo/generate_verification_receipt.py --check
```

先提交源码，再生成回执并单独提交。生成器从 Git 取排除回执后的最后一次源码提交，核对其为 HEAD 的祖先且其余文件无漂移。分支名不参与校验，可在快进合并或 detached HEAD 后重放。`--check` 需要本轮本地报告，重新核算每个样本的维度、中位数、分组总量、摘要与执行观测。五份回归报告须匹配本次 CLI 的 SHA-256 和各自的工具版本，规范报告还须匹配固定的 spec 提交。不同机器的计时和原始报告摘要会改变回执。只核对传输完整性时，可对 payload 按键排序、UTF-8、无额外空格的 JSON 计算 SHA-256，摘要本身不提供签名。

## W23 验收结果（2026-12-27，独立分支）

W23 以 `c4d256d` 为同机基线，沿用 W21 的 Core 输入和三档参数。W23 测量时版本为 `0.12.1`，默认 `prune_unused_imports = false`。按完整文件计，外部八份 `-O1`、`-O2`、`-Oz` 分别胜 **7/8、8/8、8/8**。其中 `-O2` 的 moonflac GC、MoonJLS 和 cutoff 分别比 v133 小 **531、346、49 B**。cutoff 去掉双方自定义段后仍多 24 B。`-O1` 剩 a3dfm 多 1,230 B。

**先看三个差距怎样消失。** CSE 按实际堆类型和局部组的编码增量决定是否提取。函数内多个短路检查可以共享失败出口，同一引用既用于字段测试又用于提前返回时，可由带值分支传递。三项都不需要识别文件名或应用特征。原始段大小、指令分布和分步收益见[外部剖析](external-corpus.md#w23-外部应用2026-12-27)。

16 份总表沿用固定 10 份加原外部 6 份，cutoff 和 MoonJLS 只计入外部八份。每格为总字节 / CLI 墙钟 ms，预热一次、三方轮换三次，逐文件取中位数再相加。

| 档位 | W22 B / ms | W23 B / ms | v133 B / ms | 较 W22 B | 较 v133 B | 耗时较 v133 | 体积胜场 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | 4,675,311 / 2,657.8 | 4,661,429 / 3,009.4 | 4,832,356 / 4,065.7 | -13,882 | -170,927 | -25.98% | 14/16 |
| -O2 | 4,363,530 / 7,867.9 | 4,344,394 / 8,147.3 | 4,484,274 / 14,923.1 | -19,136 | -139,880 | -45.40% | 13/16 |
| -Oz | 3,927,563 / 13,402.6 | 3,915,238 / 13,864.6 | 4,237,046 / 19,725.1 | -12,325 | -321,808 | -29.71% | 14/16 |

**再看热执行。** 下表为 `-O2` 每批耗时（ms）。6 个独立进程轮换三个版本，覆盖全部六种工具顺序，各预热 72 批、计时 72 批，逐批与原件对拍。配对变化先对同一进程的两个耗时求比再取中位数。

| 负载 | W22 | W23 | v133 | W23 较 W22 | 配对变化 |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 2.6183 | 2.5207 | 2.5267 | -3.73% | -2.96% |
| moonflac | 3.2581 | 3.2142 | 3.2116 | -1.35% | -2.68% |
| cutoff | 3.6938 | 3.7322 | 3.7633 | +1.04% | -1.37% |
| MoonJLS | 5.2770 | 5.3586 | 5.2838 | +1.55% | +1.44% |
| kernel-wasmgc | 5.6376 | 5.6558 | 5.2675 | +0.32% | -1.02% |
| self-lib-wasmgc | 5.4713 | 5.4341 | 5.5138 | -0.68% | +0.17% |

六进程 `-O2` 热执行复测（正反轮换，预热 72 批、计时 72 批）相对 W22 的变化为 −3.73% 至 +1.55%。MoonJLS 仍慢 1.55%，此前三轮 24 批的汇总差为 +7.40%。单独撤掉低收益标量提取未改善该项。完整样本不能证明零退化，详见消融记录。

**最后看组件。** 六组件输入共 2,381,606 B。W23 复用原树校验时解析的 Core，直接校验流水线返回的候选 AST，并核对导入导出 ABI。v133 不直接接受这六个组件，对照路径包含拆包、12 次 Core 优化和重新封装。每格为完整 B / 首次进程 ms / 另三次轮换的逐文件中位数之和 ms。三档总量均更小且用时更短。逐文件看，Linear 三档均由 v133 输出更小，moon-tla 在 `-Oz` 下也由 v133 更快。

| 档位 | W22 | W23 | 拆包 + v133 + 重封装 | W23 去元数据净省 B | 轮换较 W22 | 轮换较 v133 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | 1,919,224 / 2,017.4 / 1,760.9 | 1,914,408 / 1,611.1 / 1,316.2 | 1,990,793 / 1,983.3 / 1,900.8 | 467,198 | -25.26% | -30.76% |
| -O2 | 1,783,242 / 4,219.0 / 3,638.4 | 1,776,407 / 3,628.3 / 3,586.0 | 1,830,674 / 5,244.1 / 5,139.4 | 604,198 | -1.44% | -30.22% |
| -Oz | 1,572,548 / 6,326.8 / 5,914.4 | 1,568,208 / 5,874.3 / 5,874.8 | 1,714,947 / 6,908.1 / 6,869.0 | 812,397 | -0.67% | -14.47% |

`verify_component.py` 的 9 个正例共 27 份输出通过 wasm-tools 校验和 WIT 文本对照，10 个负例全部拒绝。前三个实际组件还提取 Core 运行宿主探针。额外三个计时组件只做结构、WIT 和确定性检查，未在组件运行时进行端到端调用。[固定组逐项、单项消融、复现与验证边界](known-gaps.md#w23)

## W22 真实多模块 Component 实测（独立分支）

在 `wave2/w22-real-components` 上，`-Oz` 将 6 个组件从 2,381,606 B 减到 1,572,548 B。输入和输出都去掉自定义段后仍净省 **808,057 B**。Binaryen v133 直接输入组件时 6 次均报不支持。拆出 12 个 Core 分别优化并重新封装后，v133 的总输出比本分支大 142,399 B。单看最小的 Linear 样本，v133 三档都更小。下表为最终构建，三档的轮换耗时均高于 v133 拆包路径。

| 档位 | 路径 | 输出 B | 总省 B | 缩减 | 去元数据净省 B | 首次 ms | 轮换 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | opt-component | 1,919,224 | 462,382 | 19.41% | 462,382 | 3,734.7 | 3,491.9 |
| -O1 | 拆包 + v133 + 重打包 | 1,990,793 | 390,813 | 16.41% | 390,388 | 2,830.2 | 2,518.9 |
| -O2 | opt-component | 1,783,242 | 598,364 | 25.12% | 597,363 | 8,013.3 | 8,314.6 |
| -O2 | 拆包 + v133 + 重打包 | 1,830,674 | 550,932 | 23.13% | 550,507 | 6,619.6 | 7,083.6 |
| -Oz | opt-component | 1,572,548 | 809,058 | 33.97% | 808,057 | 11,948.6 | 12,745.8 |
| -Oz | 拆包 + v133 + 重打包 | 1,714,947 | 666,659 | 27.99% | 666,234 | 9,853.0 | 9,401.8 |

[CI 对拍](../demo/verify_component.py) 在原有 6 正例、10 负例上增加 Linear、嵌套自举 WasmGC 和 WASI CLI。三档共 27 份输出通过校验和 WIT 比较。Node/V8 执行提取的模块，覆盖两种内核的 32 项调用、NaN、导出身份、自举库 5 个种子，以及 CLI 的 5 个命令场景。CLI 另用 moonrun 独立复核。组件级链接与执行仍在覆盖范围外。

[本地基准](../demo/benchmark_component.py) 另取 W10 的 moon-tla、moon-zk 两种目标产物，按文件串行轮换，首次单记，另三次取中位数求和。计入进程启动、读写和拆装，验证在计时外。输入去元数据共 2,379,869 B。[复现环境与逐组件结果](../README.md#6-component-model-对拍) · [逐文件耗时及边界](known-gaps.md#w22-component-benchmarks)

## W21 实测摘要（2026-12-25，`main` 分支）

W21 核心库仅依赖 `moonbitlang/core`，CLI 工具使用官方 `moonbitlang/async`，默认 `prune_unused_imports = false` 与零输入特判。W20（`d9c660f` 独立基线）、W21、Binaryen v133 在同机 Windows x64 上从相同原件串行轮换复测（预热 1 次、计时 3 次取逐文件中位数之和，含 CLI 启动与读写）：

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

合计 16 份三档对 Binaryen v133 体积差扩大至 **`-157,045 / -120,744 / -309,483 B`**（去 Custom 差 `-157,779 / -119,710 / -308,449 B`），优化器总耗时均低于 v133（`-10.1% / -35.1% / -19.9%`），`-Oz` 保持外部 8/8 全胜。`-O2` 下 `MoonLean GC` 翻转为 `-246 B` 领先 v133，`moonflac GC` 缩窄至 `+280 B`，`cutoff` 缩窄至 `+1,248 B`，`MoonJLS` 缩窄至 `+476 B`。官方规范优化总大小由 `219,924 B` 降至 **`176,427 B`**（较 W20 再减 353 B）。

## W20 历史摘要（2026-12-17，对应已发布 `0.11.0`）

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

## 30 秒本地验收

在仓库根目录执行 `python3 demo/quickstart_verify.py`，Windows 也可用 `python demo/quickstart_verify.py`。准备 Python 3、Node.js 24 和包含 `moonrun` 的 MoonBit 工具链，首次安装先同步 CLI 依赖。脚本仅用 Python 标准库，不需要 C 编译器、Binaryen 或 wasm-tools。

[脚本](../demo/quickstart_verify.py)先检查根库并构建 Wasm CLI。两个固定 kernel 均须匹配 SHA-256，`verify-equiv` 三档均返回 fib(10) = 55。`-Oz` 的独立输出须更小、通过 MoonBit 和 V8 校验，并在 V8 中逐项复核 4 个输入。最后一行应为 `PASS  2 pinned kernels` 加耗时。Windows 本次与其他验证并行，耗时 4.21 秒，冷构建与安装依赖可能超过 30 秒。完整回归见第 3 分钟。

## 验证闭环实录：Harness / Oracle 实际拦截的代表性缺陷与回退

- **c7ff85a**：Harness 对官方 spec `core/imports.wast` 第 137 行做对拍时发现，默认裁剪未使用导入会破坏 Wasm 链接检查。修复后将默认值改为 `prune_unused_imports = false`，并保留显式启用路径。
- **3f026f7 / W20**：`-O2` 通用边界判断合并试验曾缩小 cutoff 1,190 B、MoonJLS 420 B。六进程加长 V8 热执行复测抓出 mooncalc (+3.3%) 与 moon-cel GC (+3.9%) 回退，试验遂撤回，W20 主结果不计入该改动。
- **opt_w20_wbtest.mbt**：纯 MoonBit 解释器回归覆盖有符号边界的空接收者 trap，以及嵌套循环回边的活跃分析，作为局部缺陷的可复现回归夹具。
- **W21**：试验在 `-O2` 将短路 trap 守卫合并为 `i32.or` 时，6 进程加长 V8 热执行消融抓出 `moonflac` 较 Batch 1 退化 +14.53%（较 W20 +6.09%）、`moon-cel-gc` 较 Batch 1 退化 +3.64%、`mooncalc` 较 W20 退化 +3.37%；遂果断撤回，改为保持短路与比较分支融合的拆分守卫，并在 [`opt_w21_wbtest.mbt`](../opt_w21_wbtest.mbt) 中以 7 项白盒与纯 MoonBit 解释器等价单测固化边界语义。

## 第 1 分钟 · 核对实现与规范覆盖

[根库](../moon.pkg) 用纯 MoonBit 实现，只导入 `moonbitlang/core`，零第三方依赖。`moonbitlang/async` 由 [CLI](../cmd/main/moon.pkg) 使用。CLI 和[浏览器工作台](../web/bridge.mbt) 共用同一套核心，浏览器在本地处理文件。

线性 Wasm 和 WasmGC 经二进制解码或 WAT 汇编进入同一模块表示，可静态验证、[优化](../pipeline.mbt)、重编码、打印 WAT 或交给纯 MoonBit 解释器执行。[组件优化器](../component_opt.mbt) 递归处理嵌套组件。运行 `opt-component app.wasm --out app.opt.wasm -Oz --report-format json` 或在工作台选择 Component 样本，可查看内嵌模块的原始偏移、体积和跳过原因。导入始终保留，仅采用验证通过、导入导出 ABI 不变且更小的候选。

[官方 spec 快照](https://github.com/WebAssembly/spec/tree/4be0857b2e017869ed4c1e7e834a08bdada5caf8/test) 共 266 套 WAST。静态验证按二进制模块计，WAT 按转换路径计，解释器按执行断言计。

| 核验项 | 实测结果 |
| --- | --- |
| [静态验证](../demo/verify_validate.py) 对照 wasm-tools 1.264.0 | **6,031 / 6,031 一致**。接受 2,555，拒绝 2,764 个 invalid 和 712 个二进制 malformed |
| [优化器运行回归](../demo/verify_spec.py) · 默认 `-Oz --converge` | **114/114 套，0 失败**。17,093 条返回、709 条 trap、150 条链接失败一致，含 `core/imports.wast` 第 137 行。V8 跳过 9 项模块或动作检查 |
| [WAT 往返](../demo/verify_wat.py)（历史回归） | 二进制 → WAT → 二进制通过 **2,555** 个，打印文本也通过 `wasm-tools parse` |
| WAT 直解与负例（历史回归） | 直接解析官方原文 **2,453** 个，跳过 5 个旧式异常正例。畸形文本 **1,291 / 1,291** 拒绝，均有行列号 |
| [解释器](../demo/verify_interp.py) · 检查 266 套，执行 256 套，231 套含可执行断言 | **58,007 通过，70 跳过，0 失败**。其中 58,005 同时符合 spec 和 Node.js，2 条数组与元素段同时越界的断言仅按 spec 判定 |
| [组件优化](../demo/verify_component.py) | 14 个正例 × 3 档均通过 wasm-tools，WIT 文本一致。含原件共 56 次 jco 完整组件执行，返回值、回调、资源析构和预期 trap 均匹配，10 个负例均拒绝。两份无元数据夹具在 `-Oz` 下分别从 133 到 108 B、204 到 153 B。[逐项结果](../README.md#6-component-model-对拍) |

[静态计数边界](known-gaps.md#static-validation)排除转换阶段即被拒的 1,287 条文本、参考工具接受的 4 条畸形文本和 12 条无法转换的旧式异常用例。

**纯 MoonBit 自验证**使用 [`verify_equiv`](../equiv.mbt)。根库只依赖 MoonBit core。每个档位从原件开始优化，解码并静态验证输出，在独立实例中按顺序重放函数调用或全局读取。两个 kernel 各 32 次调用和自举 GC 库 5 个种子在三档下 **207/207 一致**。原生 CLI 无需 V8、wasm-tools 或 Binaryen。按位比较多值结果，按类别比较 guest trap。预算耗尽、参数错误、对象引用身份不能判为相同。含宿主导入的应用另做运行探针。[用法和边界](../README.md#8-优化前后等价自验证)

### 本地构建产物无头 Playwright 实测

2026-12-17，使用本机 Edge 159.0.4402.55 与 Playwright 1.66.0，以 1280 × 800 视口访问仅绑定 `127.0.0.1` 的 W19 本地构建产物。九项交互通过，覆盖四份 Core Wasm 和 WasmGC 样本的 `-Oz` 双验证、Pass Waterfall 和 Size Treemap，WAT 反汇编与汇编、双引擎执行，以及组件优化、上传和截断后恢复。嵌套组件从 204 B 缩小到 153 B，内嵌 WasmGC 从 94 B 缩小到 44 B，下载后的组件通过验证，WIT 摘要与输入一致。

| 控制台错误 | 页面异常 | 请求失败 | 非 200 HTTP 响应 |
| ---: | ---: | ---: | ---: |
| 0 | 0 | 0 | 0 |

已有 Playwright 包时可用 `NODE_PATH` 指向其 `node_modules`。首次使用且缺少该包时，可在仓库根目录运行以下命令局部安装。动图生成需要 Pillow 10.1 或更新版本，会自动重建本地工作台并通过同一套回归截帧。

```powershell
# 仅在缺少 Playwright 包时运行
npm install --prefix demo/out/playwright --no-save --package-lock=false playwright@1.66.0
python demo/build_web.py
node demo/playground_browser.js
python demo/make_demo_gif.py
```

[回归脚本](../demo/playground_browser.js) · [动图生成脚本](../demo/make_demo_gif.py) · [实际演示](demo.gif)

## 第 2 分钟 · 对照 Binaryen v133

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

固定组 90/90、外部八份 72/72 个输出通过 MoonBit、V8 和 wasm-tools 1.264.0。W18 与 W19 各 54/54 项行为探针一致，v133 为 48/54。两个 kernel 在 v133 的三档下均丢失独立导出函数身份，数值和 NaN 检查通过。 [固定组与热点诊断](known-gaps.md#w19-fixed-results) · [八份外部样本](external-corpus.md#w19-外部实测)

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

独立 6 进程加长 `-O2` V8 复测（6 进程 × 24 预热批 + 24 计时批）中，W21 相对 W20 的 7 项热执行中位数变化均在 **`[-5.44%, +0.99%]`** 内。完整三档与 6 进程数据见 [W21 V8 运行数据](known-gaps.md#w21-v8-runtime)。

**未覆盖项与差距**

- W23/W24 的 `-O2` 在[外部八份](external-corpus.md#w23-外部应用2026-12-27)上完整文件 8/8 小于 v133。去 Custom 后只有 cutoff 仍多 24 B。[固定十份](known-gaps.md#w23)中仍有三份完整文件较大，分别是 kernel-wasmgc（+13 B）、moon-zk-wasm-gc（+49 B）和 kernel-wasm（+475 B）。外部组 `-O1` 仍有 a3dfm 多 1,230 B。

- 原 78 套的宿主导入、注册链接和 `anyref` 参数共 1,448 条跳过已清零。[剩余 70 条](known-gaps.md#reference-interpreter)均因 wasm-tools 无法转换旧版异常模块，分别是 `rethrow` 12 条、`throw` 7 条、`try_catch` 31 条、`try_delegate` 20 条。另有 4 条模块指令超出 V8 容量限制，单列在报告中，不计入断言。
- 组件的[静态检查](known-gaps.md#component-model)仍不验证完整子类型和资源生命周期。[W24](#w24) 用独立 jco 运行时检查选定实例的资源操作和析构序列。

W21 通过 `moon fmt --check` 和四目标的 `moon check --deny-warn`、`moon test --deny-warn`。wasm、wasm-gc、js 各 190/190，native 191/191。额外一项通过原生文件接口读取仓库内的三个真实模块。

## 第 3 分钟 · 本地复现命令

在仓库根目录用 PowerShell 运行。需 MoonBit、Node.js 和原生编译环境，首次构建及外部对拍耗时另计。

```powershell
moon fmt --check
foreach ($target in 'wasm', 'wasm-gc', 'js', 'native') {
  moon check --target $target --deny-warn
  moon test --target $target --deny-warn
}
```

只做三档自验证，可直接对仓库内的真实 MoonBit 模块运行以下命令。返回 JSON 中的 `checks` 分列各档结果，`mismatches` 给出未通过的动作下标。

```powershell
moon run --target native cmd/main -- verify-equiv demo/fixtures/moonbit-kernel-wasm.wasm --func fib --args '[{"type":"i32","value":"25"}]'
moon test --target native --deny-warn cmd/main/equiv_wbtest.mbt
```

外部核验另需 Python、Node.js 24、wasm-tools 1.264.0 和 wasm-opt v133。在 `.spec-oracle` 中用 Git 检出上述 spec 提交。下方基线路径指向由 `c7ff85a` 构建的原生 release CLI。外部样本脚本会补齐并校验输入，复跑需换用新的报告文件名。

```powershell
moon build --target native --release --deny-warn cmd/main
python demo/verify_validate.py --spec-dir .spec-oracle
python demo/verify_spec.py --spec-dir .spec-oracle
python demo/verify_wat.py --spec-dir .spec-oracle
python demo/verify_interp.py --spec-dir .spec-oracle
python demo/verify_component.py
# CI 仍覆盖 266 套，合成样本缩至每类 10 个
python demo/verify_interp.py --spec-dir .spec-oracle --cases-per-profile 10 --jobs 4
python demo/verify_property.py
python demo/build_web.py
python demo/verify_external.py --community --download --baseline-cli /path/to/w18/main --repeat 3 --out demo/out/w19/judging-external.json
$env:MOON_BASELINE_CLI = "/path/to/w18/main"
node demo/benchmark_runtime.mjs demo/out/w11-external > demo/out/w19/runtime.json
Remove-Item Env:MOON_BASELINE_CLI
```

[固定组的三档轮换命令](../README.md#3-本地测试与对拍)以 W18 为基线，每档测三轮。固定组复验需备齐[哈希清单](../demo/w10-inputs.json)中的原件及[运行夹具](../README.md#3-本地测试与对拍)，使用 [verify_corpus.py](../demo/verify_corpus.py) 校验、[benchmark_rotating.py](../demo/benchmark_rotating.py) 轮换计时。[外部组复现说明](external-corpus.md#复现)列出原六份哈希，另见[社区增量组](external-corpus.md#社区增量组)。

[GitHub Actions CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml) · [CI 配置](../.github/workflows/ci.yml) · [GitHub Pages Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) · [Mooncakes 已发布版本](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) · [0.13.0 发版回执](release-verification.json)

[Apache-2.0](../LICENSE) · [NOTICE](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md) · [Pages LICENSE](LICENSE) · [Pages NOTICE](NOTICE) · [样本声明](../demo/fixtures/NOTICE)
