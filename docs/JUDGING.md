# moon-wasm-opt · 12 月验收评审导览

**0.9.0** 已在 Mooncakes 正式发布。下列 W18 结果基于仓库源码，新功能尚未发布。可先在 [Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) 选择内置示例，查看优化前后的双重验证结果和各段字节数。

## 30 秒本地验收

在仓库根目录执行 `python3 demo/quickstart_verify.py`，Windows 也可用 `python demo/quickstart_verify.py`。准备 Python 3、Node.js 24 和包含 `moonrun` 的 MoonBit 工具链，首次安装先同步 CLI 依赖。脚本仅用 Python 标准库，不需要 C 编译器、Binaryen 或 wasm-tools。

[脚本](../demo/quickstart_verify.py)先检查根库并构建 Wasm CLI。两个固定 kernel 均须匹配 SHA-256，`verify-equiv` 三档均返回 fib(10) = 55。`-Oz` 的独立输出须更小、通过 MoonBit 和 V8 校验，并在 V8 中逐项复核 4 个输入。最后一行应为 `PASS  2 pinned kernels` 加耗时。Windows 本次与其他验证并行，耗时 4.21 秒，冷构建与安装依赖可能超过 30 秒。完整回归见第 3 分钟。

## 第 1 分钟 · 核对实现与规范覆盖

[根库](../moon.pkg) 用纯 MoonBit 实现，只导入 `moonbitlang/core`，零第三方依赖。`moonbitlang/async` 由 [CLI](../cmd/main/moon.pkg) 使用。CLI 和[浏览器工作台](../web/bridge.mbt) 共用同一套核心，浏览器在本地处理文件。

线性 Wasm 和 WasmGC 经二进制解码或 WAT 汇编进入同一模块表示，可静态验证、[优化](../pipeline.mbt)、重编码、打印 WAT 或交给纯 MoonBit 解释器执行。[Component Model 检查器](../component.mbt) 解析外层结构和接口，复用核心验证器检查内嵌模块。

[官方 spec 快照](https://github.com/WebAssembly/spec/tree/4be0857b2e017869ed4c1e7e834a08bdada5caf8/test) 共 266 套 WAST。静态验证按二进制模块计，WAT 按转换路径计，解释器按执行断言计。

| 核验项 | 实测结果 |
| --- | --- |
| [静态验证](../demo/verify_validate.py) 对照 wasm-tools 1.264.0 | **6,031 / 6,031 一致**。接受 2,555，拒绝 2,764 个 invalid 和 712 个二进制 malformed |
| [优化器运行回归](../demo/verify_spec.py) · 默认 `-Oz --converge` | **114/114 套，0 失败**。17,093 条返回、709 条 trap、150 条链接失败一致，含 `core/imports.wast` 第 137 行。V8 跳过 9 项模块或动作检查 |
| [WAT 往返](../demo/verify_wat.py)（历史回归） | 二进制 → WAT → 二进制通过 **2,555** 个，打印文本也通过 `wasm-tools parse` |
| WAT 直解与负例（历史回归） | 直接解析官方原文 **2,453** 个，跳过 5 个旧式异常正例。畸形文本 **1,291 / 1,291** 拒绝，均有行列号 |
| [解释器](../demo/verify_interp.py) · 检查 266 套，执行 256 套，231 套含可执行断言 | **58,007 通过，70 跳过，0 失败**。其中 58,005 同时符合 spec 和 Node.js，2 条数组与元素段同时越界的断言仅按 spec 判定 |
| [组件检查](../demo/verify_component.py) | 4 个正例与参考工具一致，10 个负例均返回结构化错误 |

[静态计数边界](known-gaps.md#static-validation)排除转换阶段即被拒的 1,287 条文本、参考工具接受的 4 条畸形文本和 12 条无法转换的旧式异常用例。

**纯 MoonBit 自验证**使用 [`verify_equiv`](../equiv.mbt)。根库只依赖 MoonBit core。每个档位从原件开始优化，解码并静态验证输出，在独立实例中按顺序重放函数调用或全局读取。两个 kernel 各 32 次调用和自举 GC 库 5 个种子在三档下 **207/207 一致**。原生 CLI 无需 V8、wasm-tools 或 Binaryen。按位比较多值结果，按类别比较 guest trap。预算耗尽、参数错误、对象引用身份不能判为相同。含宿主导入的应用另做运行探针。[用法和边界](../README.md#8-优化前后等价自验证)

## 第 2 分钟 · 对照 Binaryen v133

W18 在固定 10 份和原外部 6 份上，`-O1`、`-O2`、`-Oz` 总体积分别比 Binaryen v133 小 **142,788、66,066、166,849 B**。`-O2` 优化耗时比 v133 低 39.0%，比 W17 高 3.0%。`-O1` 比 v133 慢 3.5%，`-Oz` 快 5.7%。

2026-12-16，Windows x64。W17（`c7ff85a`）与 W18 的原生 release CLI 均使用默认的 `prune_unused_imports = false`。三方从同一原件独立优化，预热一次，轮换顺序串行计时三次。表中耗时为逐文件中位数之和，含启动和读写，校验另计。差值为 W18 减 v133，去 Custom 差扣除双方自定义段及段头，胜负按完整文件计算。cutoff 与 MoonJLS 单列。

| 档位与输入 | W17 B / ms | W18 B / ms | v133 B / ms | 完整差 B | 去 Custom 差 B | 耗时较 v133 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 · 合计 16 | 4,690,565 / 3,628.1 | 4,689,568 / 3,545.1 | 4,832,356 / 3,425.2 | -142,788 | -143,522 | +3.5% | 14 / 2 |
| -O2 · 合计 16 | 4,416,482 / 7,632.8 | 4,418,208 / 7,860.2 | 4,484,274 / 12,893.1 | -66,066 | -65,032 | -39.0% | 11 / 5 |
| -Oz · 合计 16 | 4,073,249 / 16,612.2 | 4,070,197 / 16,529.9 | 4,237,046 / 17,521.2 | -166,849 | -165,815 | -5.7% | 12 / 4 |

固定组 90/90、外部八份 72/72 个输出通过 MoonBit、V8 和 wasm-tools 1.264.0。W17 与 W18 各 54/54 项行为探针一致，v133 为 48/54。两个 kernel 在 v133 的三档下均丢失独立导出函数身份，数值和 NaN 检查通过。 [固定组与热点诊断](known-gaps.md#w18-fixed-results) · [八份外部样本](external-corpus.md#w18-外部实测)

**Node 24.14.1 / V8 的 `-O2` 实测**。每格依次为文件 B / 优化器 ms / 冷启动 ms / 热执行每批 ms。优化器由运行时脚本单独计时。冷启动在新进程内只计编译和实例化，预热 1 次、测 7 次。热执行复用实例，预热 7 批、测 14 批。原件和三方三档产物轮换，逐批核对结果，取中位数。每组批量不同，百分比只在同一行比较。先测前六组，最后复测留出的 moonflac。

| 工作负载 | W17 | W18 | v133 | 热耗时较 W17 | 热耗时较 v133 |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 368,882 / 717.9 / 2.050 / 3.058 | 368,765 / 719.8 / 2.435 / 2.890 | 382,007 / 1,178.1 / 2.715 / 2.630 | -5.5% | +9.9% |
| moon-cel-linear | 492,273 / 643.0 / 1.159 / 7.056 | 492,575 / 596.6 / 1.085 / 7.115 | 498,732 / 1,888.4 / 1.142 / 7.305 | +0.8% | -2.6% |
| mooncalc | 590,121 / 1,125.3 / 5.178 / 1.881 | 589,434 / 1,172.7 / 5.199 / 2.104 | 597,462 / 1,422.4 / 5.368 / 1.923 | +11.9% | +9.4% |
| a3dfm | 290,923 / 395.8 / 1.403 / 1.546 | 291,297 / 400.9 / 1.340 / 1.521 | 293,911 / 898.9 / 1.366 / 1.392 | -1.6% | +9.3% |
| kernel-wasm | 7,679 / 23.0 / 0.348 / 2.954 | 7,708 / 24.4 / 0.291 / 2.789 | 7,106 / 54.7 / 0.283 / 2.750 | -5.6% | +1.4% |
| kernel-wasmgc | 4,471 / 21.7 / 0.353 / 20.431 | 4,326 / 22.0 / 0.369 / 19.461 | 4,282 / 42.0 / 0.328 / 18.641 | -4.7% | +4.4% |
| moonflac | 54,747 / 94.0 / 0.480 / 1.728 | 54,991 / 99.0 / 0.513 / 1.823 | 53,364 / 250.5 / 0.491 / 1.706 | +5.5% | +6.9% |

W18 的热耗时较 W17 有 4 组下降，moon-cel GC、a3dfm、线性和 GC kernel 分别下降 5.5%、1.6%、5.6% 和 4.7%。线性 moon-cel、mooncalc、moonflac 分别上升 0.8%、11.9%、5.5%。相对 v133，只有线性 moon-cel 的中位数更低。mooncalc 前、后七个计时批次的中位数分别为 2.216 和 1.829 ms，短测对预热进度和系统负载敏感。另用三个新进程各预热 30 批、计时 30 批，线性 moon-cel 三次都慢于 v133，mooncalc 相对 W17 的差距则收窄。两轮均未显示普遍加速。CPU 采样显示，mooncalc 仍在切片和复制循环上耗时，a3dfm 的主要热点仍有三个循环，moonflac 的解码与 PCM 回调也未被本轮规约消除。 [全部三档](known-gaps.md#w18-v8-runtime)

**未覆盖项与差距**

- 相对 W17，三档分别减少 997 B、增加 1,726 B、减少 3,052 B。两类内核展示了不同取舍，线性内核把容量检查内联到填充循环，`-O2` 增加 29 B。GC 内核把可变容器的数组和长度拆到局部变量，减少 145 B。留出的 moonflac 在三档下比 v133 分别少 387 B、多 1,627 B、少 150 B。
- 原 78 套的宿主导入、注册链接和 `anyref` 参数共 1,448 条跳过已清零。[剩余 70 条](known-gaps.md#reference-interpreter)均因 wasm-tools 无法转换旧版异常模块，分别是 `rethrow` 12 条、`throw` 7 条、`try_catch` 31 条、`try_delegate` 20 条。另有 4 条模块指令超出 V8 容量限制，单列在报告中，不计入断言。
- 组件检查[尚未覆盖](known-gaps.md#component-model)完整子类型、资源生命周期和组件执行。

W18 通过 `moon fmt --check` 和四目标的 `moon check --deny-warn`、`moon test --deny-warn`。wasm、wasm-gc、js 各 177/177，native 178/178。额外一项通过原生文件接口读取仓库内的三个真实模块。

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
python demo/verify_external.py --community --download --baseline-cli /path/to/w17/main --repeat 3 --out demo/out/w18/judging-external.json
$env:MOON_BASELINE_CLI = "/path/to/w17/main"
node demo/benchmark_runtime.mjs demo/out/w11-external moon-cel-gc moon-cel-linear mooncalc a3dfm kernel-wasm kernel-wasmgc moonflac > demo/out/w18/runtime.json
Remove-Item Env:MOON_BASELINE_CLI
```

[固定组的三档轮换命令](../README.md#3-本地测试与对拍)以 W17 为基线，每档测三轮。固定组复验需备齐[哈希清单](../demo/w10-inputs.json)中的原件及[运行夹具](../README.md#3-本地测试与对拍)，使用 [verify_corpus.py](../demo/verify_corpus.py) 校验、[benchmark_rotating.py](../demo/benchmark_rotating.py) 轮换计时。[外部组复现说明](external-corpus.md#复现)列出原六份哈希，另见[社区增量组](external-corpus.md#社区增量组)。

[GitHub Actions CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml) · [CI 配置](../.github/workflows/ci.yml) · [GitHub Pages Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) · [Mooncakes 已发布版本](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) · [0.9.0 发版回执](release-verification.json)

[Apache-2.0](../LICENSE) · [NOTICE](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md) · [Pages LICENSE](LICENSE) · [Pages NOTICE](NOTICE) · [样本声明](../demo/fixtures/NOTICE)
