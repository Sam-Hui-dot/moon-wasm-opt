# 第三方 MoonBit 应用的体积与运行结果

用两位作者公开发布的三个 Wasm 文件，比较 moon-wasm-opt 与 Binaryen v133。每次优化都从原件开始。三个档位各执行一次，共检查 18 个输出。这里仅比较文件字节数和下面列出的行为，未测量速度。

## 结果

2026-12-12 在 Windows x64 上使用 moon-wasm-opt 原生 release CLI（优化器源码 `258a1d0`）、Node.js 24.14.1、wasm-tools 1.264.0。表中差值为 moon-wasm-opt 减去 Binaryen，负值表示 moon-wasm-opt 更小。

| 应用 | 档位 | 原始 B | moon-wasm-opt B | Binaryen B | 差值 B |
| --- | --- | ---: | ---: | ---: | ---: |
| moon-cel WasmGC | -O1 | 484,793 | 465,115 | 406,487 | +58,628 |
| moon-cel WasmGC | -O2 | 484,793 | 408,530 | 382,007 | +26,523 |
| moon-cel WasmGC | -Oz | 484,793 | 354,254 | 369,173 | −14,919 |
| moon-cel 线性 Wasm | -O1 | 647,344 | 591,162 | 519,163 | +71,999 |
| moon-cel 线性 Wasm | -O2 | 647,344 | 536,577 | 498,732 | +37,845 |
| moon-cel 线性 Wasm | -Oz | 647,344 | 503,553 | 454,582 | +48,971 |
| MoonLean WasmGC | -O1 | 270,687 | 261,137 | 234,142 | +26,995 |
| MoonLean WasmGC | -O2 | 270,687 | 227,944 | 209,663 | +18,281 |
| MoonLean WasmGC | -Oz | 270,687 | 207,480 | 204,029 | +3,451 |

moon-wasm-opt 在 moon-cel WasmGC 的 `-Oz` 上产物更小，另外八组由 Binaryen 领先。三份输入独立于原有十份语料，不能用此表推断所有 MoonBit 应用的表现。两个工具使用同名预设，各自的优化流程不同。

## 哪些段影响了 `-Oz` 的结果

对两款工具生成的文件分别运行 `inspect --format json`。下表沿用上表的相减顺序，段大小包含段头。其余字节是文件总差值扣除 Code 和 Data 后的余额。

| 应用 | Code 差值 B | Data 差值 B | 其余差值 B |
| --- | ---: | ---: | ---: |
| moon-cel WasmGC | −28,981 | +11,139 | +2,923 |
| moon-cel 线性 Wasm | +47,528 | +779 | +664 |
| MoonLean WasmGC | +222 | 0 | +3,229 |

moon-cel 的线性版有 47,528 字节的差距来自 Code 段，值得优先检查函数体和调用开销。MoonLean 的 Code 段仅差 222 字节，先查其他段更有价值。这些数字只能定位差距所在的段，无法单独判断是哪一步优化造成的。

## 复现

安装 Node.js 24、Python 3、MoonBit、Binaryen v133 和 wasm-tools 1.264.0 后，在仓库根目录运行以下命令。

```sh
moon build --release --target native cmd/main
python demo/verify_external.py --download
```

脚本仅在显式传入 `--download` 时下载缺失的文件。也可用 `--inputs DIR` 指定预先备好的三份文件。SHA-256 与[脚本内清单](../demo/verify_external.py)不一致时停止。默认输入目录为 `demo/out/w11-external/`，完整运行通过后生成其中的 `results.json`，记录输入网址、哈希、工具版本、CLI 哈希、Binaryen 参数和每组体积。报告只写新文件，复跑请用 `--out` 指定新路径。仓库不附带这些外部二进制。

- [moon-cel](https://github.com/XinOrigin/moon-cel/tree/ad0ad20885de2b2e2c351ecff97c8f2db1b52bc5/docs) 的 `moon_cel_arena_gc.wasm` 和 `moon_cel_arena_wasm.wasm` 使用固定提交。按[上游工作负载](https://github.com/XinOrigin/moon-cel/blob/ad0ad20885de2b2e2c351ecff97c8f2db1b52bc5/scripts/build_web_demo.py)调用五次 `arena_run(id, 5)` 并检查各自的校验值。另编译含中文字符串的 CEL 表达式，用同一句柄对两组输入求值，检查一假一真、完整 JSON 响应和释放结果。
- [MoonLean 在线教程](https://lukehoban.com/moonlean/leankernel/) 的 `playground.wasm` 来自部署地址，按文件哈希固定，无法从地址推断构建提交。上游更新后需提供哈希相同的本地副本才能重放。按[上游宿主设置](https://github.com/lukehoban/moonlean/blob/ed758e4eca7b761945578bba4107dc3dc90bae9b/tutorial/test.mjs)启用 JS 字符串内建函数。检查定理通过及公理依赖、证明类型不符、未定义标识符三种响应。

原件和全部 18 个输出均通过 moon-wasm-opt、wasm-tools 与 V8 验证。每个输出的导出名称与种类、上述探针结果都与对应原件一致。探针只覆盖这些调用，无法证明任意输入的语义等价。
