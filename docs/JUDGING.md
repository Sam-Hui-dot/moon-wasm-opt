# moon-wasm-opt · 12 月验收评审导览

**0.9.0** 已在 Mooncakes 正式发布。下列 W16 结果基于仓库源码，新功能尚未发布。可先在 [Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) 选择内置示例，查看优化前后的双重验证结果和各段字节数。

## 第 1 分钟 · 核对实现与规范覆盖

[根库](../moon.pkg) 用纯 MoonBit 实现，只导入 `moonbitlang/core`，零第三方依赖。`moonbitlang/async` 由 [CLI](../cmd/main/moon.pkg) 使用。CLI 和[浏览器工作台](../web/bridge.mbt) 共用同一套核心，浏览器在本地处理文件。

线性 Wasm 和 WasmGC 经二进制解码或 WAT 汇编进入同一模块表示，可静态验证、[优化](../pipeline.mbt)、重编码、打印 WAT 或交给纯 MoonBit 解释器执行。[Component Model 检查器](../component.mbt) 解析外层结构和接口，复用核心验证器检查内嵌模块。

[官方 spec 快照](https://github.com/WebAssembly/spec/tree/4be0857b2e017869ed4c1e7e834a08bdada5caf8/test) 共 266 套 WAST。静态验证按二进制模块计，WAT 按转换路径计，解释器按执行断言计。

| 核验项 | 实测结果 |
| --- | --- |
| [静态验证](../demo/verify_validate.py) 对照 wasm-tools 1.264.0 | **6,031 / 6,031 一致**。接受 2,555，拒绝 2,764 个 invalid 和 712 个二进制 malformed |
| [WAT 往返](../demo/verify_wat.py) | 二进制 → WAT → 二进制通过 **2,555** 个，打印文本也通过 `wasm-tools parse` |
| WAT 直解与负例 | 直接解析官方原文 **2,453** 个，跳过 5 个旧式异常正例。畸形文本 **1,291 / 1,291** 拒绝，均有行列号 |
| [解释器](../demo/verify_interp.py) · 检查 266 套，执行 256 套，231 套含可执行断言 | **58,007 通过，70 跳过，0 失败**。其中 58,005 同时符合 spec 和 Node.js，2 条数组与元素段同时越界的断言仅按 spec 判定 |
| [组件检查](../demo/verify_component.py) | 4 个正例与参考工具一致，10 个负例均返回结构化错误 |

[静态计数边界](known-gaps.md#static-validation)排除转换阶段即被拒的 1,287 条文本、参考工具接受的 4 条畸形文本和 12 条无法转换的旧式异常用例。

**纯 MoonBit 自验证**使用 [`verify_equiv`](../equiv.mbt)。根库只依赖 MoonBit core。每个档位从原件开始优化，解码并静态验证输出，在独立实例中按顺序重放函数调用或全局读取。两个 kernel 各 32 次调用和自举 GC 库 5 个种子在三档下 **207/207 一致**。原生 CLI 无需 V8、wasm-tools 或 Binaryen。按位比较多值结果，按类别比较 guest trap。预算耗尽、参数错误、对象引用身份不能判为相同。含宿主导入的应用另做运行探针。[用法和边界](../README.md#8-优化前后等价自验证)

## 第 2 分钟 · 对照 Binaryen v133

`-O1` 从落后 554,691 B 变为领先 **61,089 B**，去 Custom 后领先 **61,823 B**。16 份比 W15 共缩小 615,780 B。代价是合计耗时从 W15 的 2,008.7 ms 增至 2,809.4 ms，仍比同轮 v133 的 3,248.7 ms 快 13.52%。外部组时间优势为 4.85%，其中 moon-cel GC、MoonLean 和 mooncalc 单项较慢。

2026-12-15，Windows x64。W15（`9058f54`）、W16、Binaryen v133 的 native release CLI 均从同一原件开始，每工具每输入每档预热一次，串行轮换首个工具，固定组测五次，外部组测三次。时间为逐输入墙钟中位数之和，含启动和文件读写，不含验证和探针。两组合计使用未舍入值。差值均为 W16 相对 v133，负值表示更小或更快。按完整文件判胜负，去 Custom 列从双方文件中扣除全部自定义段及段头。

| 档位与输入 | W15 B / ms | W16 B / ms | v133 B / ms | 完整差 B | 去 Custom 差 B | 耗时变化 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 · 固定 10 份 | 2,932,204 / 1,051.0 | 2,615,808 / 1,382.1 | 2,667,937 / 1,748.7 | -52,129 | -52,585 | -20.97% | 7 / 3 |
| -O1 · 外部 6 份 | 2,454,843 / 957.7 | 2,155,459 / 1,427.3 | 2,164,419 / 1,500.0 | -8,960 | -9,238 | -4.85% | 3 / 3 |
| -O1 · 合计 16 份 | 5,387,047 / 2,008.7 | 4,771,267 / 2,809.4 | 4,832,356 / 3,248.7 | -61,089 | -61,823 | -13.52% | 10 / 6 |
| -O2 · 固定 10 份 | 2,409,741 / 4,635.0 | 2,409,741 / 4,189.9 | 2,449,135 / 6,550.5 | -39,394 | -38,672 | -36.04% | 7 / 3 |
| -O2 · 外部 6 份 | 2,021,778 / 4,585.9 | 2,021,778 / 4,353.2 | 2,035,139 / 7,031.9 | -13,361 | -13,049 | -38.09% | 3 / 3 |
| -O2 · 合计 16 份 | 4,431,519 / 9,220.9 | 4,431,519 / 8,543.1 | 4,484,274 / 13,582.4 | -52,755 | -51,721 | -37.10% | 10 / 6 |
| -Oz · 固定 10 份 | 2,198,156 / 10,399.3 | 2,195,653 / 9,814.6 | 2,294,238 / 9,009.4 | -98,585 | -97,863 | +8.94% | 8 / 2 |
| -Oz · 外部 6 份 | 1,915,515 / 9,869.3 | 1,913,446 / 8,962.1 | 1,942,808 / 9,390.1 | -29,362 | -29,050 | -4.56% | 3 / 3 |
| -Oz · 合计 16 份 | 4,113,671 / 20,268.7 | 4,109,099 / 18,776.7 | 4,237,046 / 18,399.5 | -127,947 | -126,913 | +2.05% | 11 / 5 |

`-O2` 的 16 份 SHA-256 与 W15 全部一致。`-Oz` 七份线性模块合计减少 4,572 B，九份 GC 模块哈希不变。两组合计比 v133 小 127,947 B，优化耗时多 2.05%。线性 moon-cel 的 Code 段差距从 18,848 B 降至 18,163 B，完整文件仍大 19,512 B。留出 moonflac 在管线定型后复测。`-O1` 比 W15 少 3,395 B，仍比 v133 多 165 B，扣除 Custom 后多 125 B。`-O2` 和 `-Oz` 全文件分别多 1,383 B 和 170 B。 [固定组分段与逐项数据](known-gaps.md#sprint-w16-same-host-measurements) · [外部组与留出数据](external-corpus.md#同机结果)

固定组 90/90、外部组 54/54 份输出通过 MoonBit、V8 和 wasm-tools 1.264.0 验证。W16 和 W15 的行为探针各 48/48，v133 为固定 24/30、外部 18/18。两个 kernel 在 v133 三档下都丢失了导出函数的独立身份，数值调用和 NaN 检查通过。

**未覆盖项与差距**

- `-O1` 保持单轮、关闭外提。固定组仍有线性 kernel、自举 CLI 和 GC zk 三份较大，外部组仍有线性 moon-cel、a3dfm 和 moonflac 三份较大。速度结论仅适用于本次轮换计时。
- 原 78 套的宿主导入、注册链接和 `anyref` 参数共 1,448 条跳过已清零。[剩余 70 条](known-gaps.md#reference-interpreter)均因 wasm-tools 无法转换旧版异常模块，分别是 `rethrow` 12 条、`throw` 7 条、`try_catch` 31 条、`try_delegate` 20 条。另有 4 条模块指令超出 V8 容量限制，单列在报告中，不计入断言。
- 组件检查[尚未覆盖](known-gaps.md#component-model)完整子类型、资源生命周期和组件执行。

W16 本地通过 `moon fmt --check`、四目标 `check` 和 `test --deny-warn`。wasm、wasm-gc、js 各 162/162，native 163/163，额外一项使用原生文件接口读取仓库内的三个真实模块。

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

外部核验另需 Python、Node.js 24、wasm-tools 1.264.0 和 wasm-opt v133。在 `.spec-oracle` 中用 Git 检出上述 spec 提交。下方基线路径指向由 `9058f54` 构建的原生 release CLI。最后一条命令会补齐并校验外部输入，复跑需换用新的报告文件名。

```powershell
moon build --target native --release --deny-warn cmd/main
python demo/verify_validate.py --spec-dir .spec-oracle
python demo/verify_wat.py --spec-dir .spec-oracle
python demo/verify_interp.py --spec-dir .spec-oracle
python demo/verify_component.py
# CI 仍覆盖 266 套，合成样本缩至每类 10 个
python demo/verify_interp.py --spec-dir .spec-oracle --cases-per-profile 10 --jobs 4
python demo/verify_external.py --download --baseline-cli /path/to/w15/main --repeat 3 --out demo/out/judging-external.json
```

固定组复验需备齐[哈希清单](../demo/w10-inputs.json)中的原件及[运行夹具](../README.md#3-本地测试与对拍)，使用 [verify_corpus.py](../demo/verify_corpus.py) 校验、[benchmark_rotating.py](../demo/benchmark_rotating.py) 轮换计时。[外部组复现说明](external-corpus.md#复现)列出六份原件哈希和基线参数。

[GitHub Actions CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml) · [CI 配置](../.github/workflows/ci.yml) · [GitHub Pages Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) · [Mooncakes 已发布版本](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) · [0.9.0 发版回执](release-verification.json)

[Apache-2.0](../LICENSE) · [NOTICE](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md) · [Pages LICENSE](LICENSE) · [Pages NOTICE](NOTICE) · [样本声明](../demo/fixtures/NOTICE)
