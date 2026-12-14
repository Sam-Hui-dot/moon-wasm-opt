# moon-wasm-opt · 12 月验收评审导览

源码版本 **0.8.0**。下表汇总 [`ea1e09b`](https://github.com/Sam-Hui-dot/moon-wasm-opt/commit/ea1e09ba4c268d5b1908af7901d0e2296beac421) 收录的实测记录。可先在 [Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) 选择内置示例，查看优化前后的双重验证结果和各段字节数。

## 第 1 分钟 · 核对实现与规范覆盖

[根库](../moon.pkg) 用纯 MoonBit 实现，只导入 `moonbitlang/core`，零第三方依赖。`moonbitlang/async` 由 [CLI](../cmd/main/moon.pkg) 使用。CLI 和[浏览器工作台](../web/bridge.mbt) 共用同一套核心，浏览器在本地处理文件。

线性 Wasm 和 WasmGC 经二进制解码或 WAT 汇编进入同一模块表示，可静态验证、[优化](../pipeline.mbt)、重编码、打印 WAT 或交给纯 MoonBit 解释器执行。[Component Model 检查器](../component.mbt) 解析外层结构和接口，复用核心验证器检查内嵌模块。

[官方 spec 快照](https://github.com/WebAssembly/spec/tree/4be0857b2e017869ed4c1e7e834a08bdada5caf8/test) 共 266 套 WAST。静态验证按二进制模块计，WAT 按转换路径计，解释器按执行断言计。

| 核验项 | 实测结果 |
| --- | --- |
| [静态验证](../demo/verify_validate.py) 对照 wasm-tools 1.264.0 | **6,031 / 6,031 一致**。接受 2,555，拒绝 2,764 个 invalid 和 712 个二进制 malformed |
| [WAT 往返](../demo/verify_wat.py) | 二进制 → WAT → 二进制通过 **2,555** 个，打印文本也通过 `wasm-tools parse` |
| WAT 直解与负例 | 直接解析官方原文 **2,453** 个，跳过 5 个旧式异常正例。畸形文本 **1,291 / 1,291** 拒绝，均有行列号 |
| [解释器](../demo/verify_interp.py) · 选定 78 套 | **19,716 通过，1,448 跳过，0 失败**。其中 19,319 同时符合 spec 和 Node.js，397 仅对照 spec |
| [组件检查](../demo/verify_component.py) | 4 个正例与参考工具一致，10 个负例均返回结构化错误 |

[静态计数边界](known-gaps.md#static-validation)排除转换阶段即被拒的 1,287 条文本、参考工具接受的 4 条畸形文本和 12 条无法转换的旧式异常用例。

## 第 2 分钟 · 对照 Binaryen v133

2026-12-13，Windows x64，同机串行运行原生 CLI。每工具每输入预热一次，固定组轮换 5 次，外部组轮换 3 次。按完整文件大小判胜负。耗时为逐输入墙钟中位数之和，含进程启动和文件读写。合计由两组未舍入数据相加后取一位小数。

| `-Oz` 输入 | W13 B / ms | v133 B / ms | W13 − v133 字节 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: |
| [固定 10 份](known-gaps.md#w13--oz) | 2,198,156 / 8,500.3 | 2,294,238 / 8,134.3 | −96,082 | 8 / 2 |
| [5 位外部作者的 6 份产物](external-corpus.md#同机结果) | 1,915,515 / 9,276.1 | 1,942,808 / 9,570.4 | −27,293 | 3 / 3 |
| **合计 16 份** | **4,113,671 / 17,776.3** | **4,237,046 / 17,704.7** | **−123,375** | **11 / 5** |

固定组耗时比 W12 后的基线 `d2d0d93`（7,874.4 ms）增加 **7.95%**，比 v133 增加 **4.50%**。外部组比 v133 少 27,293 B，耗时低 **3.08%**。合并后 W13 比 v133 多用 **71.7 ms**。逐项字节和耗时见 [README 实测表](../README.md#实测验证结果)。

**未覆盖项与差距**

- [固定组](known-gaps.md#sprint-w13-same-host-measurements)的 `-O1`、`-O2` 分别比 v133 大 264,267 B、123,935 B。两档各 10 份均较大。
- [外部组](external-corpus.md#段分布)的线性 moon-cel 在 `-Oz` 下 Code 段多 **18,848 B**（约 18.8 KB），全文件多 20,197 B。moonflac GC 多 **170 B**。它在 W12 已测，W13 调参期间留出，定型后复测。
- [解释器跳过项](known-gaps.md#reference-interpreter)中，1,439 条需宿主导入，8 条依赖已注册模块，1 条需传入 `anyref`。其中 WasmGC 涉及 `gc/i31.wast` 的 4 条宿主导入和 `gc/extern.wast` 的 1 条 `anyref`。组件检查[尚未覆盖](known-gaps.md#component-model)完整子类型、资源生命周期和组件执行。

## 第 3 分钟 · 本地复现命令

在仓库根目录用 PowerShell 运行。需 MoonBit、Node.js 和原生编译环境，首次构建及外部对拍耗时另计。

```powershell
moon fmt --check
foreach ($target in 'wasm', 'wasm-gc', 'js', 'native') {
  moon check --target $target --deny-warn
  moon test --target $target --deny-warn
}
```

外部核验另需 Python、Node.js 24、wasm-tools 1.264.0 和 wasm-opt v133。在 `.spec-oracle` 中用 Git 检出上述 spec 提交。最后一条命令会补齐并校验外部输入，复跑需换用新的报告文件名。

```powershell
moon build --target native --release --deny-warn cmd/main
python demo/verify_validate.py --spec-dir .spec-oracle
python demo/verify_wat.py --spec-dir .spec-oracle
python demo/verify_interp.py --spec-dir .spec-oracle
python demo/verify_external.py --download --repeat 3 --out demo/out/judging-external.json
```

固定组复验需备齐[哈希清单](../demo/w10-inputs.json)中的原件及[运行夹具](../README.md#3-本地测试与对拍)，使用 [verify_corpus.py](../demo/verify_corpus.py) 校验、[benchmark_rotating.py](../demo/benchmark_rotating.py) 轮换计时。[外部组复现说明](external-corpus.md#复现)列出六份原件哈希和基线参数。

[GitHub Actions CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml) · [CI 配置](../.github/workflows/ci.yml) · [GitHub Pages Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) · [Mooncakes 已发布版本](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) · [0.8.0 发版回执](release-verification.json)

[Apache-2.0](../LICENSE) · [NOTICE](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md) · [Pages LICENSE](LICENSE) · [Pages NOTICE](NOTICE) · [样本声明](../demo/fixtures/NOTICE)
