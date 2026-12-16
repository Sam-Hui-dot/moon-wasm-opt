# moon-wasm-opt · 12 月验收评审导览

**0.9.0** 已在 Mooncakes 正式发布。下列 W17 结果基于仓库源码，新功能尚未发布。可先在 [Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) 选择内置示例，查看优化前后的双重验证结果和各段字节数。

## 30 秒本地验收

在仓库根目录执行 `python3 demo/quickstart_verify.py`，Windows 也可用 `python demo/quickstart_verify.py`。准备 Python 3、Node.js 24 和包含 `moonrun` 的 MoonBit 工具链，首次安装先同步 CLI 依赖。脚本仅用 Python 标准库，不需要 C 编译器、Binaryen 或 wasm-tools。

[脚本](../demo/quickstart_verify.py)先检查根库并构建 Wasm CLI。两个固定 kernel 均须匹配 SHA-256，`verify-equiv` 三档均返回 fib(10) = 55。`-Oz` 的独立输出须更小、通过 MoonBit 和 V8 校验，并在 V8 中逐项复核 4 个输入。最后一行应为 `PASS  2 pinned kernels` 加耗时。Windows 本次与其他验证并行，耗时 4.20 秒，冷构建与安装依赖可能超过 30 秒。完整回归见第 3 分钟。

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

原 16 份样本的 48 项对比中，W17 默认模式相对 W16 有 **36 项缩小、12 项持平、0 项变大**。`-O1` 和 `-Oz` 各有 16 项缩小，`-O2` 有 4 项缩小。相对 v133，三档合计分别小 141,791、67,792 和 163,797 B。本轮三档优化耗时均低于 v133、均高于 W16。新增的 cutoff 与 MoonJLS 三档均比 v133 大，单列在增量组。

2026-12-16，Windows x64。W16（`d306262`）、W17（默认保留全部导入）与 Binaryen v133 的原生 release CLI 从同一原件独立优化，每组预热一次，轮换顺序串行计时三次。时间为逐文件中位数之和，含启动和读写，不含验证。差值为 W17 减 v133，负值表示更小或更快。去 Custom 差扣除双方自定义段及段头，胜负按完整字节。固定 10 份和原外部 6 份组成 16 份，增量 2 份单列。

| 档位与输入 | W16 B / ms | W17 B / ms | v133 B / ms | 完整差 B | 去 Custom 差 B | 耗时变化 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 · 合计 16 | 4,771,267 / 2,357.0 | 4,690,565 / 2,909.1 | 4,832,356 / 3,119.0 | -141,791 | -142,525 | -6.73% | 14 / 2 |
| -O2 · 合计 16 | 4,431,519 / 6,861.0 | 4,416,482 / 7,146.6 | 4,484,274 / 12,788.9 | -67,792 | -66,758 | -44.12% | 11 / 5 |
| -Oz · 合计 16 | 4,109,099 / 16,078.3 | 4,073,249 / 16,469.3 | 4,237,046 / 17,120.8 | -163,797 | -162,763 | -3.80% | 12 / 4 |

线性 moon-cel 的 `-Oz` Code 差从 +18,163 缩到 +1,683 B，完整文件仍大 4,382 B。`-O2` 默认保留未用导入，MoonLean GC 和 mooncalc GC 的导入段分别比 v133 大 911 B 和 869 B。管线冻结后复测留出的 moonflac，三档相对 v133 分别为 −348、+1,383 和 −139 B。

固定组 90/90、外部八份 72/72 个输出通过 MoonBit、V8 和 wasm-tools 1.264.0。W17 与 W16 各 54/54 项行为探针一致，v133 为 48/54。两个 kernel 在 v133 的三档下均丢失独立导出函数身份，数值和 NaN 检查通过。 [七组 V8 应用与内核实测](known-gaps.md#w17-v8-runtime) · [八份外部样本](external-corpus.md#w17-外部实测)

**未覆盖项与差距**

- `-O1` 原 16 份中线性 kernel 和 a3dfm 仍比 v133 大 592 B 和 2,101 B。
- `-O2` 七组热执行中位数均比 v133 高，线性 moon-cel 差距最小（0.5%），moonflac 最大（12.3%），mooncalc 为 6.8%。计时取决于预热、主机负载和 V8 版本。
- 原 78 套的宿主导入、注册链接和 `anyref` 参数共 1,448 条跳过已清零。[剩余 70 条](known-gaps.md#reference-interpreter)均因 wasm-tools 无法转换旧版异常模块，分别是 `rethrow` 12 条、`throw` 7 条、`try_catch` 31 条、`try_delegate` 20 条。另有 4 条模块指令超出 V8 容量限制，单列在报告中，不计入断言。
- 组件检查[尚未覆盖](known-gaps.md#component-model)完整子类型、资源生命周期和组件执行。

W17 本地通过 `moon fmt --check`、四目标 `check` 和 `test --deny-warn`。wasm、wasm-gc、js 各 168/168，native 169/169，额外一项使用原生文件接口读取仓库内的三个真实模块。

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

外部核验另需 Python、Node.js 24、wasm-tools 1.264.0 和 wasm-opt v133。在 `.spec-oracle` 中用 Git 检出上述 spec 提交。下方基线路径指向由 `d306262` 构建的原生 release CLI。外部样本脚本会补齐并校验输入，复跑需换用新的报告文件名。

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
python demo/verify_external.py --community --download --baseline-cli /path/to/w16/main --repeat 3 --out demo/out/judging-external.json
node demo/benchmark_runtime.mjs > demo/out/judging-runtime.json
```

[固定组的三档轮换命令](../README.md#3-本地测试与对拍)以 W16 为基线，每档测三轮。固定组复验需备齐[哈希清单](../demo/w10-inputs.json)中的原件及[运行夹具](../README.md#3-本地测试与对拍)，使用 [verify_corpus.py](../demo/verify_corpus.py) 校验、[benchmark_rotating.py](../demo/benchmark_rotating.py) 轮换计时。[外部组复现说明](external-corpus.md#复现)列出原六份哈希，另见[社区增量组](external-corpus.md#社区增量组)。

[GitHub Actions CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml) · [CI 配置](../.github/workflows/ci.yml) · [GitHub Pages Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) · [Mooncakes 已发布版本](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) · [0.9.0 发版回执](release-verification.json)

[Apache-2.0](../LICENSE) · [NOTICE](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md) · [Pages LICENSE](LICENSE) · [Pages NOTICE](NOTICE) · [样本声明](../demo/fixtures/NOTICE)
