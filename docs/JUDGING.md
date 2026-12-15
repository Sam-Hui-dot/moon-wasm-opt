# moon-wasm-opt · 12 月验收评审导览

**0.9.0** 已在 Mooncakes 正式发布。W14 的优化实测见第 2 分钟，W15 的解释器与静态验证结果见第 1 分钟。可先在 [Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) 选择内置示例，查看优化前后的双重验证结果和各段字节数。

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

## 第 2 分钟 · 对照 Binaryen v133

2026-12-15，Windows x64，W13、W14 与 v133 原生 CLI 同机串行。每工具每输入预热一次，固定组轮换 5 次，外部组轮换 3 次。按完整文件大小判胜负。耗时为逐输入墙钟中位数之和，含进程启动和文件读写。合计使用未舍入值。

| 档位与输入 | W14 B / ms | v133 B / ms | 字节差 | 耗时变化 | 胜 / 负 |
| --- | ---: | ---: | ---: | ---: | ---: |
| -O2 · 固定 10 份 | 2,409,741 / 4,571.0 | 2,449,135 / 6,564.5 | -39,394 | -30.37% | 7 / 3 |
| -O2 · 外部 6 份 | 2,021,778 / 6,117.6 | 2,035,139 / 7,582.8 | -13,361 | -19.32% | 3 / 3 |
| -O2 · 合计 16 份 | 4,431,519 / 10,688.6 | 4,484,274 / 14,147.4 | -52,755 | -24.45% | 10 / 6 |
| -Oz · 固定 10 份 | 2,198,156 / 13,174.1 | 2,294,238 / 9,843.4 | -96,082 | +33.84% | 8 / 2 |
| -Oz · 外部 6 份 | 1,915,515 / 11,360.4 | 1,942,808 / 10,217.4 | -27,293 | +11.19% | 3 / 3 |
| -Oz · 合计 16 份 | 4,113,671 / 24,534.4 | 4,237,046 / 20,060.8 | -123,375 | +22.30% | 11 / 5 |

[固定组](known-gaps.md#sprint-w14-same-host-measurements)的 `-O2` 关闭函数和序列外提，十份比 W13 小 163,329 B，比 v133 小 39,394 B。固定组 `-O2` 同一批二进制按相同顺序做了三组独立的五轮计时，W14 / v133 依次为 7,439.0 / 8,088.5、6,781.0 / 8,002.2、4,571.0 / 6,564.5 ms。表中用最后一组。仅最后一组低于 5,716 ms，未稳定达标。两组的 `-Oz` 均逐份保持 W13 的输出哈希。固定 90/90、外部 54/54 份输出通过三方验证。W14 运行对拍 48/48，W13 同样全过。v133 固定 24/30，两个 kernel 的导出函数身份在三档下都发生变化，外部 18/18。

[Node/V8 计算负载](../README.md#2-真实语料的运行校验)每批 1,024 次，原件 → W14 `-O2` 的中位耗时为线性 8.384 → 8.621 ms，GC 51.917 → 51.283 ms。两项相对 W13 的合并中位数分别下降 0.26% 和 1.49%。与未优化原件相比，线性慢 2.82%，GC 快 1.22%。分次结果有升有降，无法排除运行退化。

**未覆盖项与差距**

- 线性 kernel、GC kernel 和 GC zk 仍分别多 573、189、190 B。GC TLA 仅领先 46 B。 `-O1` 固定组仍多 264,267 B。
- [外部组](external-corpus.md#同机结果)的 moonflac 在本轮定型后复测。外部 `-O2` 合计比 v133 小 13,361 B。moon-cel GC、a3dfm、mooncalc 获胜，线性 moon-cel、MoonLean、moonflac 分别多 3,680、4,060、1,383 B。moonflac 的 `-Oz` 仍多 170 B。线性 moon-cel 在 `-Oz` 下全文件多 20,197 B。
- 原 78 套的宿主导入、注册链接和 `anyref` 参数共 1,448 条跳过已清零。[剩余 70 条](known-gaps.md#reference-interpreter)均因 wasm-tools 无法转换旧版异常模块，分别是 `rethrow` 12 条、`throw` 7 条、`try_catch` 31 条、`try_delegate` 20 条。另有 4 条模块指令超出 V8 容量限制，单列在报告中，不计入断言。
- 组件检查[尚未覆盖](known-gaps.md#component-model)完整子类型、资源生命周期和组件执行。

W15 本地通过格式检查及四目标的 `check` 和 `test --deny-warn`，每目标 156/156。固定组和外部组共 16 份输入的 `-O2`、`-Oz` 产物共 32 份，哈希均与 W14 相同，全部通过 MoonBit、V8、wasm-tools 验证。上表耗时沿用 W14 实测。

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
python demo/verify_component.py
# CI 仍覆盖 266 套，合成样本缩至每类 10 个
python demo/verify_interp.py --spec-dir .spec-oracle --cases-per-profile 10 --jobs 4
python demo/verify_external.py --download --repeat 3 --out demo/out/judging-external.json
```

固定组复验需备齐[哈希清单](../demo/w10-inputs.json)中的原件及[运行夹具](../README.md#3-本地测试与对拍)，使用 [verify_corpus.py](../demo/verify_corpus.py) 校验、[benchmark_rotating.py](../demo/benchmark_rotating.py) 轮换计时。[外部组复现说明](external-corpus.md#复现)列出六份原件哈希和基线参数。

[GitHub Actions CI](https://github.com/Sam-Hui-dot/moon-wasm-opt/actions/workflows/ci.yml) · [CI 配置](../.github/workflows/ci.yml) · [GitHub Pages Playground](https://sam-hui-dot.github.io/moon-wasm-opt/) · [Mooncakes 已发布版本](https://mooncakes.io/docs/Sam-Hui-dot/moon-wasm-opt) · [0.9.0 发版回执](release-verification.json)

[Apache-2.0](../LICENSE) · [NOTICE](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md) · [Pages LICENSE](LICENSE) · [Pages NOTICE](NOTICE) · [样本声明](../demo/fixtures/NOTICE)
