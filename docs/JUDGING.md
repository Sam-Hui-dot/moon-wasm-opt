# moon-wasm-opt · 12 月验收评审导览

**0.11.0** 是本次待发布版本，当前主实测结果为 W20。仓库 `main` 分支已完成 W20 通用提速迭代。可先在 [Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) 选择内置示例，查看优化前后的双重验证结果和各段字节数。

## W20 实测摘要（2026-12-17）

W20 保持纯 MoonBit、零第三方根依赖和默认 `prune_unused_imports = false`。W19、W20、Binaryen v133 在同机 Windows x64 上从相同原件串行轮换复测（预热 1 次、计时 3 次取逐文件中位数之和，含 CLI 启动与读写）。全 18 份输入在 `-O1` / `-O2` / `-Oz` 下的 54 份产物均与 W19 的 SHA-256 逐字节一致，同时三档优化器总耗时均低于 Binaryen v133：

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
| [组件优化](../demo/verify_component.py) | 6 个正例 × 3 档均通过 wasm-tools，WIT 文本与提取模块运行结果一致，10 个负例均拒绝。两份无元数据夹具在 `-Oz` 下分别从 133 到 108 B、204 到 153 B。[逐项结果](../README.md#6-component-model-对拍) |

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

**Node 24.14.1 / V8 的 `-O2` 实测**。每格依次为文件 B / 优化器 ms / 冷启动 ms / 热执行每批 ms。运行脚本单独计时，冷启动在新进程内只计编译和实例化，预热 1 次、测 7 次。热执行复用实例，预热 7 批、测 14 批。原件和三方三档产物轮换，逐批核对结果，取中位数。每组批量不同，百分比只在同一行比较。

| 工作负载 | W18 | W19 | v133 | 热耗时较 W18 | 热耗时较 v133 |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 368,765 / 886.4 / 2.264 / 2.940 | 368,765 / 919.7 / 2.159 / 2.710 | 382,007 / 1,317.6 / 2.903 / 3.267 | -7.8% | -17.0% |
| moon-cel-linear | 492,575 / 645.5 / 1.111 / 7.088 | 492,575 / 763.0 / 1.118 / 6.732 | 498,732 / 2,076.9 / 1.175 / 7.056 | -5.0% | -4.6% |
| mooncalc | 589,434 / 1,403.8 / 5.510 / 2.088 | 589,434 / 1,323.7 / 5.367 / 1.931 | 597,462 / 1,466.2 / 5.609 / 2.168 | -7.5% | -10.9% |
| a3dfm | 291,297 / 406.2 / 1.407 / 1.378 | 291,297 / 407.7 / 1.379 / 1.282 | 293,911 / 924.1 / 1.400 / 1.418 | -7.0% | -9.6% |
| moonflac | 54,991 / 103.7 / 0.509 / 1.691 | 54,991 / 96.0 / 0.540 / 1.648 | 53,364 / 252.0 / 0.564 / 1.734 | -2.5% | -5.0% |
| kernel-wasm | 7,708 / 22.0 / 0.316 / 2.744 | 7,708 / 22.8 / 0.475 / 2.737 | 7,106 / 51.8 / 0.313 / 2.745 | -0.3% | -0.3% |
| kernel-wasmgc | 4,326 / 23.1 / 0.344 / 17.550 | 4,326 / 20.9 / 0.362 / 17.301 | 4,282 / 41.3 / 0.330 / 16.869 | -1.4% | +2.6% |

18 份输入的 `-O1` 和 `-O2` 产物逐份与 W18 的 SHA-256 一致。本轮 `-O2` 的七个热执行中位数均低于 W18，相同字节的计时差异只能反映测量波动。`-Oz` 下线性 moon-cel 热执行由 7.100 变为 7.187 ms，GC 版由 3.457 变为 3.500 ms。 [运行数据](known-gaps.md#w19-v8-runtime)

**未覆盖项与差距**

- 两项改写仅在 `-Oz` 启用。cutoff、MoonJLS、线性 moon-cel 从比 v133 大 1,590、105、4,368 B 变为小 464、740、27,020 B。策略冻结后复测 moonflac，三档相对 v133 分别为 −387、+1,627、−757 B。 [指令和段差值](external-corpus.md#w19-的两项尺寸优化)

- 原 78 套的宿主导入、注册链接和 `anyref` 参数共 1,448 条跳过已清零。[剩余 70 条](known-gaps.md#reference-interpreter)均因 wasm-tools 无法转换旧版异常模块，分别是 `rethrow` 12 条、`throw` 7 条、`try_catch` 31 条、`try_delegate` 20 条。另有 4 条模块指令超出 V8 容量限制，单列在报告中，不计入断言。
- 组件检查[尚未覆盖](known-gaps.md#component-model)完整子类型、资源生命周期和组件执行。

W19 通过 `moon fmt --check` 和四目标的 `moon check --deny-warn`、`moon test --deny-warn`。wasm、wasm-gc、js 各 181/181，native 182/182。额外一项通过原生文件接口读取仓库内的三个真实模块。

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

[GitHub Actions CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml) · [CI 配置](../.github/workflows/ci.yml) · [GitHub Pages Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) · [Mooncakes 已发布版本](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) · [0.11.0 发版回执](release-verification.json)

[Apache-2.0](../LICENSE) · [NOTICE](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md) · [Pages LICENSE](LICENSE) · [Pages NOTICE](NOTICE) · [样本声明](../demo/fixtures/NOTICE)
