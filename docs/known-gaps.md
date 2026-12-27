# Current coverage and remaining gaps

The current published Mooncakes version is `0.12.1` (including **W21** and `moon 0.1.20261218` compatibility). The optimizer, static core validator, Core Wasm and GC interpreter, WAT tools and Component Model inspector and optimizer are implemented in MoonBit. The CLI and browser workbench use the same core library. Binaryen v133 serves as the independent size and timing reference in the benchmarks. [Benchmark and validation results](../README.md#实测验证结果)

## W23

2026-12-27，Windows x64，Core Ultra 9 275HX，moon 0.1.20261126，Node 24.14.1，V8 13.6.233.17-node.44，wasm-tools 1.227.1，Binaryen v133。W22 为 `c4d256d`，W23 是 `wave3/w23-o2-sweep-and-component-speed` 的 native release 构建。两者默认保留导入，发布版本仍为 0.12.1。所有改写只依赖 Wasm 结构和编码成本。

### 16 份同口径结果和两份增量

各格为文件 B / 含进程启动与读写的 ms。每档每文件预热一次，三方串行轮换三次，先取逐文件中位数再求和。体积胜场按完整文件严格小于 v133 计。合计 16 = 固定 10 + 原外部 6。外部 8 = 原外部 6 + cutoff 和 MoonJLS，两行汇总存在重叠。原件哈希与 W10 及外部清单一致，保留 W10 对 moon-zk 源码快照的 dirty 标记。

| 档位 | W22 B / ms | W23 B / ms | v133 B / ms | 较 W22 B | 较 v133 B | 耗时较 v133 | 体积胜场 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 固定 10 | 2,567,624 / 1,279.5 | 2,561,773 / 1,480.4 | 2,667,937 / 2,174.5 | -5,851 | -106,164 | -31.92% | 9/10 |
| -O1 外部 6 | 2,107,687 / 1,378.3 | 2,099,656 / 1,529.0 | 2,164,419 / 1,891.1 | -8,031 | -64,763 | -19.15% | 5/6 |
| -O1 合计 16 | 4,675,311 / 2,657.8 | 4,661,429 / 3,009.4 | 4,832,356 / 4,065.7 | -13,882 | -170,927 | -25.98% | 14/16 |
| -O1 增量 2 | 122,868 / 96.0 | 121,658 / 94.6 | 122,580 / 161.9 | -1,210 | -922 | -41.57% | 2/2 |
| -O1 外部 8 | 2,230,555 / 1,474.3 | 2,221,314 / 1,623.6 | 2,286,999 / 2,053.1 | -9,241 | -65,685 | -20.92% | 7/8 |
| -O2 固定 10 | 2,378,586 / 3,640.6 | 2,370,287 / 3,709.3 | 2,449,135 / 7,221.0 | -8,299 | -78,848 | -48.63% | 7/10 |
| -O2 外部 6 | 1,984,944 / 4,227.3 | 1,974,107 / 4,438.0 | 2,035,139 / 7,702.1 | -10,837 | -61,032 | -42.38% | 6/6 |
| -O2 合计 16 | 4,363,530 / 7,867.9 | 4,344,394 / 8,147.3 | 4,484,274 / 14,923.1 | -19,136 | -139,880 | -45.40% | 13/16 |
| -O2 增量 2 | 112,312 / 279.7 | 110,193 / 274.8 | 110,588 / 814.2 | -2,119 | -395 | -66.25% | 2/2 |
| -O2 外部 8 | 2,097,256 / 4,507.0 | 2,084,300 / 4,712.9 | 2,145,727 / 8,516.3 | -12,956 | -61,427 | -44.66% | 8/8 |
| -Oz 固定 10 | 2,101,634 / 6,570.1 | 2,096,529 / 6,518.0 | 2,294,238 / 9,602.2 | -5,105 | -197,709 | -32.12% | 8/10 |
| -Oz 外部 6 | 1,825,929 / 6,832.5 | 1,818,709 / 7,346.6 | 1,942,808 / 10,122.8 | -7,220 | -124,099 | -27.43% | 6/6 |
| -Oz 合计 16 | 3,927,563 / 13,402.6 | 3,915,238 / 13,864.6 | 4,237,046 / 19,725.1 | -12,325 | -321,808 | -29.71% | 14/16 |
| -Oz 增量 2 | 104,788 / 527.2 | 103,734 / 400.1 | 107,250 / 1,050.5 | -1,054 | -3,516 | -61.91% | 2/2 |
| -Oz 外部 8 | 1,930,717 / 7,359.7 | 1,922,443 / 7,746.7 | 2,050,058 / 11,173.4 | -8,274 | -127,615 | -30.67% | 8/8 |

| 固定输入 | 档位 | W22 B / ms | W23 B / ms | v133 B / ms | 差 B |
| --- | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm.wasm | -O1 | 9,098 / 29.6 | 9,098 / 24.6 | 8,509 / 36.0 | +589 |
| moonbit-kernel-wasmgc.wasm | -O1 | 5,606 / 19.7 | 5,606 / 19.7 | 5,667 / 26.6 | -61 |
| moonbit-self-cli-wasm.wasm | -O1 | 334,415 / 141.4 | 334,370 / 154.9 | 339,214 / 277.6 | -4,844 |
| moonbit-self-lib-wasmgc.wasm | -O1 | 169,317 / 116.1 | 168,502 / 136.8 | 174,119 / 168.0 | -5,617 |
| moon-tla-wasm.wasm | -O1 | 647,322 / 295.9 | 646,754 / 437.5 | 688,606 / 556.0 | -41,852 |
| moon-tla-wasm-gc.wasm | -O1 | 292,669 / 187.8 | 289,513 / 187.9 | 302,058 / 235.3 | -12,545 |
| moon-zk-wasm.wasm | -O1 | 433,082 / 184.0 | 432,914 / 196.3 | 445,573 / 337.0 | -12,659 |
| moon-zk-wasm-gc.wasm | -O1 | 17,903 / 30.5 | 17,839 / 29.8 | 17,968 / 45.0 | -129 |
| moon-pprof-wasm.wasm | -O1 | 511,186 / 201.6 | 510,976 / 214.4 | 521,731 / 352.9 | -10,755 |
| moon-pprof-wasm-gc.wasm | -O1 | 147,026 / 72.9 | 146,201 / 78.5 | 164,492 / 140.3 | -18,291 |
| moonbit-kernel-wasm.wasm | -O2 | 7,585 / 32.0 | 7,581 / 27.6 | 7,106 / 74.4 | +475 |
| moonbit-kernel-wasmgc.wasm | -O2 | 4,295 / 32.1 | 4,295 / 31.8 | 4,282 / 60.3 | +13 |
| moonbit-self-cli-wasm.wasm | -O2 | 307,880 / 464.1 | 307,703 / 557.1 | 314,985 / 744.1 | -7,282 |
| moonbit-self-lib-wasmgc.wasm | -O2 | 152,840 / 280.9 | 152,025 / 280.0 | 154,365 / 532.3 | -2,340 |
| moon-tla-wasm.wasm | -O2 | 611,769 / 957.2 | 610,247 / 886.2 | 636,485 / 1494.8 | -26,238 |
| moon-tla-wasm-gc.wasm | -O2 | 269,946 / 488.7 | 266,206 / 510.3 | 274,549 / 1099.1 | -8,343 |
| moon-zk-wasm.wasm | -O2 | 403,926 / 440.5 | 403,465 / 453.7 | 414,762 / 826.8 | -11,297 |
| moon-zk-wasm-gc.wasm | -O2 | 15,257 / 43.8 | 15,141 / 39.7 | 15,092 / 124.6 | +49 |
| moon-pprof-wasm.wasm | -O2 | 471,190 / 621.4 | 470,489 / 642.7 | 478,382 / 1222.2 | -7,893 |
| moon-pprof-wasm-gc.wasm | -O2 | 133,898 / 280.0 | 133,135 / 280.1 | 149,127 / 1042.2 | -15,992 |
| moonbit-kernel-wasm.wasm | -Oz | 7,312 / 33.1 | 7,316 / 31.9 | 6,928 / 74.3 | +388 |
| moonbit-kernel-wasmgc.wasm | -Oz | 4,315 / 38.5 | 4,315 / 33.1 | 4,180 / 64.2 | +135 |
| moonbit-self-cli-wasm.wasm | -Oz | 270,563 / 765.1 | 270,509 / 783.8 | 287,204 / 949.3 | -16,695 |
| moonbit-self-lib-wasmgc.wasm | -Oz | 144,069 / 534.4 | 144,019 / 531.1 | 150,256 / 689.4 | -6,237 |
| moon-tla-wasm.wasm | -Oz | 521,464 / 1464.4 | 520,618 / 1749.8 | 593,526 / 2150.9 | -72,908 |
| moon-tla-wasm-gc.wasm | -Oz | 253,324 / 867.1 | 250,143 / 898.0 | 267,744 / 1631.2 | -17,601 |
| moon-zk-wasm.wasm | -Oz | 347,364 / 1347.0 | 347,217 / 973.5 | 381,247 / 1030.9 | -34,030 |
| moon-zk-wasm-gc.wasm | -Oz | 14,393 / 61.6 | 14,327 / 64.7 | 14,814 / 191.0 | -487 |
| moon-pprof-wasm.wasm | -Oz | 412,719 / 1055.0 | 412,376 / 1056.0 | 443,862 / 1334.5 | -31,486 |
| moon-pprof-wasm-gc.wasm | -Oz | 126,111 / 404.0 | 125,689 / 396.0 | 144,477 / 1486.5 | -18,788 |

[外部八份逐文件对照、段字节和指令计数](external-corpus.md#w23-外部应用2026-12-27)。W23 按实际编码计算新增局部的字节增量。具体堆类型使用带符号 s33，短引用直接占 1 B。末组类型相同就只付计数 LEB 增量，另起组还需计入组数变化。每次选中候选都会更新当前组，仍要求去掉重叠后净省至少 2 B。出口改写保留短路及 trap 顺序，按函数和全模块的编码大小把关。

### W23 V8 热执行

下表为 `-O2` 每批 ms。每个负载每轮启动 6 个新 Node 进程，各进程按轮换次序实例化三份优化结果，复用实例，预热 24 批、计时 24 批。每批先计时再与原件逐项比较。moonflac 包括 PCM 回调，两个控制台应用比较完整输出，内核调用 `gc_point_score`，自举库循环五个种子。不同负载的批量不同。

| 负载 | 每批次数 | W22 ms | W23 ms | v133 ms | 较 W22 | 较 v133 | 配对变化 | 慢于 W22 的进程 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 8 | 1.9904 | 1.9440 | 1.9581 | -2.33% | -0.72% | -0.72% | 8/18 |
| moonflac | 512 | 4.3604 | 4.3050 | 4.2473 | -1.27% | +1.36% | +0.90% | 9/18 |
| cutoff | 96 | 4.9063 | 5.0075 | 4.9960 | +2.06% | +0.23% | +2.93% | 13/18 |
| MoonJLS | 32 | 3.6445 | 3.9141 | 3.6324 | +7.40% | +7.75% | +2.99% | 15/18 |
| kernel-wasmgc | 128 | 5.3020 | 5.4078 | 4.9867 | +2.00% | +8.44% | +1.29% | 17/18 |
| self-lib-wasmgc | 50 | 3.4732 | 3.1377 | 3.1746 | -9.66% | -1.16% | -4.05% | 6/18 |

每轮先取每进程批耗时中位数。前三个时间列再取所有进程的中位数，常规变化按两列时间之比计算。配对变化先在每个进程内计算 W23 相对 W22 的百分比，再取中位数。后者能部分抵消进程间的系统负载变化。第一轮 moon-cel GC 的常规变化为 +8.61%，进程内变化从 −10.1% 到 +16.0%，故对 O1 和 O2 各加两轮六进程，保留首轮在内的全部 18 个进程。Oz 为 6 个进程。每格为常规变化 / 配对变化。

| 负载 | -O1 | -O2 | -Oz |
| --- | ---: | ---: | ---: |
| moon-cel-gc | +6.62% / +2.39% | -2.33% / -0.72% | +3.02% / +2.06% |
| moonflac | +4.66% / -1.10% | -1.27% / +0.90% | +0.50% / +0.02% |
| cutoff | -1.89% / -1.39% | +2.06% / +2.93% | +2.71% / -1.70% |
| MoonJLS | +0.32% / -0.31% | +7.40% / +2.99% | +2.05% / -2.73% |
| kernel-wasmgc | +0.57% / -1.42% | +2.00% / +1.29% | -0.50% / -2.69% |
| self-lib-wasmgc | +3.07% / +1.80% | -9.66% / -4.05% | +0.50% / +2.40% |

下表前三列为 `-O2` 单项消融，每列相对其直接前一阶段。后三列为最终版对 W22。每格独立六进程，百分比为耗时变化。同字节由 SHA-256 确认。首次探索用较短的自举库批量（5 次）观察到 +21.83%，moonflac（256 次）为 +7.02%，同一轮字节相同的内核也有 −7.26%。扩批后按上表固定批量重测，单项结果见下表。W21 已撤回的 `i32.or` 陷阱合并没有重新启用。

| 负载 | 精确 CSE | 再共享 trap | 再转发返回值 | 整组首次 | 整组第2次 | 整组第3次 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | +2.04% | -1.50% | -2.44% | +8.61% | -0.01% | -7.20% |
| moonflac | -2.50% | +0.48% | -0.13% | +0.99% | +0.99% | -6.57% |
| cutoff | +2.27% | -0.50% | 同字节 | +1.17% | +1.48% | +2.95% |
| MoonJLS | -0.31% | -3.76% | -1.75% | +4.83% | +9.81% | +4.27% |
| kernel-wasmgc | 同字节 | 同字节 | 同字节 | 同字节 | 同字节 | 同字节 |
| self-lib-wasmgc | +1.26% | +1.51% | +1.01% | -3.02% | -10.28% | -15.01% |

**正反轮换复核。** 24 批三轮中，MoonJLS 的 18 进程汇总变化为 +7.40%，配对中位数为 +2.99%。同字节内核也有 17/18 个进程显示 W23 偏慢。为减少固定前序和分层编译的干扰，另用 6 个新进程覆盖三方全部排列，每轮完整轮换后反向，预热、计时各 72 批。表中为 ms/批，保留前面所有短测结果。三档热测涉及的 54 个产物 SHA-256 均与外部或固定组报告吻合。

| 负载 | W22 | W23 | v133 | W23 较 W22 | 配对变化 |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 2.6183 | 2.5207 | 2.5267 | -3.73% | -2.96% |
| moonflac | 3.2581 | 3.2142 | 3.2116 | -1.35% | -2.68% |
| cutoff | 3.6938 | 3.7322 | 3.7633 | +1.04% | -1.37% |
| MoonJLS | 5.2770 | 5.3586 | 5.2838 | +1.55% | +1.44% |
| kernel-wasmgc | 5.6376 | 5.6558 | 5.2675 | +0.32% | -1.02% |
| self-lib-wasmgc | 5.4713 | 5.4341 | 5.5138 | -0.68% | +0.17% |

单独将两个控制台负载放入六版本同场对照，使用同样的 6 进程、72 + 72 批，加入 W22 第二份实例作为噪声对照。不同批次的绝对时间不混合计算。

| 负载 | W22 | CSE | CSE + trap | W23 | v133 | W22 再实例化 | W23 较 W22 | 配对变化 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| MoonJLS | 5.3615 | 5.4767 | 5.5030 | 5.5122 | 5.5144 | 5.3541 | +2.81% | +2.76% |
| cutoff | 5.2951 | 5.3635 | 5.3160 | 5.3685 | 5.4538 | 5.3166 | +1.39% | +0.85% |

检查 WAT 后又单独关闭恰好两次出现且预估净省 2 B 的标量候选，保留引用类型精确计费。该临时构建使 moonflac、MoonJLS、cutoff 分别增加 24、37、46 B。以临时构建为分母，再做 6 进程正反轮换 72 + 72 批，保留提取的 W23 在这三项分别为 −1.82%、−4.10%、−0.29%，配对变化为 −1.82%、−0.13%、−1.39%。其余三项 moon-cel GC、内核、自举库配对变化分别为 −1.45%、−0.20%、−0.72%。撤销这类提取没有带来可复现的热执行收益，最终保留。W23 的 MoonJLS 对 W22 在较长三方测试仍慢 1.55%，六版本测试慢 2.81%。没有证据把短测的全部差距归给某个单项，也不能据此宣称零退化。

### W23 Component

六个组件共 2,381,606 B（去元数据 2,379,869 B），含 8 个 Linear 和 4 个 WasmGC 模块。每格为 **完整 B / 首次 ms / 轮换 ms**。首次单独计时，此后三次轮换取逐文件中位数求和。每次均启动新进程，不清空文件系统缓存。校验、WIT 对照、strip 和哈希在计时外。v133 直接读取六份组件均失败，故计入递归拆包、每个 Core 各一次 v133 调用和重新封装的时间。

| 档位 | W22 | W23 | 拆包 + v133 + 重封装 | W23 去元数据净省 B | 轮换较 W22 | 轮换较 v133 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | 1,919,224 / 2,017.4 / 1,760.9 | 1,914,408 / 1,611.1 / 1,316.2 | 1,990,793 / 1,983.3 / 1,900.8 | 467,198 | -25.26% | -30.76% |
| -O2 | 1,783,242 / 4,219.0 / 3,638.4 | 1,776,407 / 3,628.3 / 3,586.0 | 1,830,674 / 5,244.1 / 5,139.4 | 604,198 | -1.44% | -30.22% |
| -Oz | 1,572,548 / 6,326.8 / 5,914.4 | 1,568,208 / 5,874.3 / 5,874.8 | 1,714,947 / 6,908.1 / 6,869.0 | 812,397 | -0.67% | -14.47% |

| 组件 | 档位 | W22 | W23 | 拆包 + v133 + 重封装 |
| --- | ---: | ---: | ---: | ---: |
| linear | -O1 | 9,374 / 30.0 / 28.4 | 9,374 / 30.6 / 26.4 | 8,760 / 74.1 / 71.7 |
| self-gc | -O1 | 175,266 / 242.8 / 237.4 | 174,451 / 191.5 / 200.2 | 180,129 / 218.5 / 221.9 |
| wasi-cli | -O1 | 337,334 / 234.5 / 240.9 | 337,289 / 179.4 / 195.9 | 341,899 / 310.2 / 315.1 |
| moon-tla | -O1 | 650,241 / 758.6 / 629.9 | 649,673 / 597.0 / 438.0 | 691,291 / 656.8 / 622.8 |
| moon-zk | -O1 | 436,207 / 439.2 / 341.1 | 436,039 / 298.8 / 226.9 | 448,458 / 411.0 / 353.9 |
| pair-gc | -O1 | 310,802 / 312.5 / 283.3 | 307,582 / 313.8 / 228.8 | 320,256 / 312.7 / 315.5 |
| linear | -O2 | 7,836 / 42.9 / 40.8 | 7,832 / 46.1 / 44.2 | 7,357 / 121.9 / 118.1 |
| self-gc | -O2 | 157,478 / 586.1 / 477.6 | 156,663 / 371.2 / 435.2 | 158,990 / 617.5 / 622.9 |
| wasi-cli | -O2 | 310,785 / 509.5 / 484.2 | 310,608 / 504.8 / 458.0 | 317,660 / 762.5 / 756.0 |
| moon-tla | -O2 | 614,674 / 1,580.5 / 1,371.3 | 613,152 / 1,541.9 / 1,486.6 | 639,160 / 1,599.0 / 1,551.3 |
| moon-zk | -O2 | 407,037 / 568.7 / 569.0 | 406,576 / 513.4 / 528.3 | 417,637 / 863.3 / 844.0 |
| pair-gc | -O2 | 285,432 / 931.3 / 695.5 | 281,576 / 650.9 / 633.7 | 289,870 / 1,279.9 / 1,247.1 |
| linear | -Oz | 7,563 / 59.5 / 44.9 | 7,567 / 57.5 / 40.9 | 7,179 / 133.2 / 112.1 |
| self-gc | -Oz | 148,727 / 952.1 / 598.3 | 148,677 / 954.3 / 599.6 | 154,779 / 764.7 / 793.5 |
| wasi-cli | -Oz | 273,468 / 802.0 / 798.4 | 273,414 / 785.5 / 805.4 | 289,879 / 930.3 / 957.7 |
| moon-tla | -Oz | 524,369 / 2,463.6 / 2,490.3 | 523,523 / 2,208.2 / 2,467.0 | 596,201 / 2,180.5 / 2,219.6 |
| moon-zk | -Oz | 350,475 / 883.7 / 995.3 | 350,328 / 939.6 / 940.1 | 384,122 / 1,011.6 / 1,048.6 |
| pair-gc | -Oz | 267,946 / 1,166.0 / 987.2 | 264,699 / 929.2 / 1,021.8 | 282,787 / 1,887.7 / 1,737.6 |

组件解码时已经用指令偏移做了 Core 静态校验。`validate_embedded_cores` 只按原顺序报告错误。优化路径以绝对载荷偏移保存原始字节和 AST，整棵树通过后逐个取出并释放缓存项。内部流水线返回编码结果和最终 AST。缩小的候选仍需静态校验及递归类型规范化后的导入、导出 ABI 比较。单个成功改写的 Core 从三次原件解码、一次候选解码降到一次原件解码。独立的 inspect 和 validate 路径不保留 AST 缓存。多模块输入在完成原树检查前会同时持有所有 Core，峰值内存尚未测量。对照包含优化器变化，不能把所有耗时差都归因于解码次数。

### W23 本地验证与边界

- `moon info` 没有改变公开接口。`moon fmt --check`、四目标 `check` 和 `test --deny-warn` 通过。wasm、wasm-gc 和 JS 各 209 项，native 210 项。新增六项覆盖声明成本、实际引用提取、嵌套 trap、带值早退、嵌套大模块与诊断。
- 外部三方共 72 份全部通过三重校验和宿主探针。固定组单独运行 `verify_corpus.py --reuse --repeat 1`，60 份全部通过 MoonBit、V8、wasm-tools。W23 的 30 份运行等价，v133 的 24 份等价。v133 两个内核三档均改变重复导出函数的引用身份，32 个调用和 NaN 结果仍匹配。固定组计时取自独立的三方轮换。
- `verify_component.py` 接受 9 个正例、拒绝 10 个负例。27 份优化结果通过校验和 WIT 对比。前三个实际组件提取的 Core 有 Node 对拍，CLI 的五个命令场景另经 moonrun 检查。计时组额外三份和 v133 拆包结果只检查结构、WIT 与输出确定性。组件运行时、完整资源生命周期和跨模块优化仍未覆盖。
- `python -m unittest discover -s demo -p 'test_*.py'` 通过 17 项。`verify_property.py --cases-per-profile 20 --jobs 4` 对四种生成配置的 80 个模块及四档产物做三重校验，每档 1,202 个返回、78 个 trap 匹配。`build_web.py` 的 5 个 Node 冒烟用例通过。未启动浏览器，未用 CI 的 wasm-tools 1.264.0 或 moon 0.1.20261218 复测，也未重跑全套官方规范。
- W23 的 16 份 CLI 轮换总耗时三档均高于同轮 W22。Linear 内核的 `-Oz` 多 4 B，对应最小组件也多 4 B。六组件三档汇总均小于且快于拆包 v133，但 Linear 组件三档仍由 v133 更小，moon-tla 的 `-Oz` 轮换也由 v133 更快。O2 和 Oz 相对 W22 的组件轮换差距不足 2%，一次机器上的中位数无法证明稳定加速。

### W23 复现

将两份 native release CLI 分别保存在独立路径。下列示例用 PowerShell，先让 `$base` 指向 W22 的 main.exe，PATH 中放入指定版本的 wasm-tools 和 wasm-opt。三方对比沿用 `--all-features --disable-custom-descriptors --disable-compact-imports`。报告目录用新路径。

```powershell
moon build --release --target native --deny-warn cmd/main
$cli = (Resolve-Path _build/native/release/build/cmd/main/main.exe).Path
$env:MOON_BASELINE_CLI = $base
$env:MOON_HOT_BALANCED = "0"
python demo/verify_component.py
python demo/benchmark_component.py --baseline-cli $base --repeat 3 --out demo/out/w23/component.json
python demo/verify_corpus.py --reuse --repeat 1 --out demo/out/w23/fixed.json
python demo/verify_external.py --community --inputs demo/out/w17/inputs --wasm-tools-version 1.227.1 --baseline-cli $base --repeat 3 --out demo/out/w23/external.json
foreach ($preset in 'O1','O2','Oz') {
  python demo/benchmark_rotating.py --baseline-cli $base --current-cli $cli --preset $preset --repeat 3 --out "demo/out/w23/$preset.json"
  $env:MOON_HOT_PRESET = "-$preset"
  $rounds = if ($preset -eq 'Oz') { 1 } else { 3 }
  foreach ($i in 1..$rounds) {
    node demo/benchmark_runtime.mjs --extended demo/out/w17/inputs > "demo/out/w23/hot-$preset-$i.json"
  }
}
$env:MOON_HOT_PRESET = "-O2"
$env:MOON_HOT_BALANCED = "1"
node demo/benchmark_runtime.mjs --extended demo/out/w17/inputs > demo/out/w23/balanced.json
```

## W21 实测摘要（2026-12-25，`main` 分支）

W21 保持纯 MoonBit、零第三方根依赖、默认 `prune_unused_imports = false` 与零输入特判。W20（`d9c660f` 独立基线）、W21、Binaryen v133 在同机 Windows x64 上从相同原件串行轮换复测（预热 1 次、计时 3 次取逐文件中位数之和，含启动与读写）：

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

## W21 fixed results

On 2026-12-25 we built W20 (`d9c660f`) and W21 on Windows x64. Both native CLIs kept `prune_unused_imports = false`. Each tool optimized the same original once for warm-up and three times in rotating order. Cells show file bytes and median wall time in ms, including startup and I/O. Deltas subtract v133. Core bytes exclude custom sections and their headers. The [eight external applications](external-corpus.md#w21-外部实测) include two separately scored additions.

| Input | Preset | W20 B / ms | W21 B / ms | v133 B / ms | Δ B | Δ core B |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm.wasm | -O1 | 9,101 / 16.2 | 9,098 / 17.2 | 8,509 / 26.6 | +589 | +553 |
| moonbit-kernel-wasmgc.wasm | -O1 | 5,619 / 15.2 | 5,606 / 17.5 | 5,667 / 24.2 | -61 | -97 |
| moonbit-self-cli-wasm.wasm | -O1 | 334,530 / 243.3 | 334,415 / 182.7 | 339,214 / 212.8 | -4,799 | -4,849 |
| moonbit-self-lib-wasmgc.wasm | -O1 | 169,833 / 110.4 | 169,317 / 112.8 | 174,119 / 122.8 | -4,802 | -4,852 |
| moon-tla-wasm.wasm | -O1 | 648,060 / 374.6 | 647,322 / 379.0 | 688,606 / 462.5 | -41,284 | -41,329 |
| moon-tla-wasm-gc.wasm | -O1 | 295,225 / 174.7 | 292,669 / 205.8 | 302,058 / 193.1 | -9,389 | -9,438 |
| moon-zk-wasm.wasm | -O1 | 433,636 / 182.9 | 433,082 / 193.8 | 445,573 / 254.2 | -12,491 | -12,535 |
| moon-zk-wasm-gc.wasm | -O1 | 17,947 / 20.3 | 17,903 / 21.0 | 17,968 / 33.3 | -65 | -113 |
| moon-pprof-wasm.wasm | -O1 | 511,466 / 250.9 | 511,186 / 269.6 | 521,731 / 293.6 | -10,545 | -10,592 |
| moon-pprof-wasm-gc.wasm | -O1 | 147,971 / 84.4 | 147,026 / 105.8 | 164,492 / 123.0 | -17,466 | -17,517 |
| moonbit-kernel-wasm.wasm | -O2 | 7,708 / 34.4 | 7,585 / 25.9 | 7,106 / 62.5 | +479 | +550 |
| moonbit-kernel-wasmgc.wasm | -O2 | 4,326 / 30.4 | 4,295 / 30.1 | 4,282 / 50.6 | +13 | +84 |
| moonbit-self-cli-wasm.wasm | -O2 | 312,016 / 378.1 | 307,880 / 486.9 | 314,985 / 590.6 | -7,105 | -7,034 |
| moonbit-self-lib-wasmgc.wasm | -O2 | 154,202 / 278.4 | 152,840 / 322.8 | 154,365 / 439.5 | -1,525 | -1,454 |
| moon-tla-wasm.wasm | -O2 | 618,282 / 876.4 | 611,769 / 1,119.9 | 636,485 / 1,322.3 | -24,716 | -24,643 |
| moon-tla-wasm-gc.wasm | -O2 | 274,092 / 511.4 | 269,946 / 624.9 | 274,549 / 962.8 | -4,603 | -4,530 |
| moon-zk-wasm.wasm | -O2 | 408,987 / 420.0 | 403,926 / 515.6 | 414,762 / 721.9 | -10,836 | -10,763 |
| moon-zk-wasm-gc.wasm | -O2 | 15,415 / 45.3 | 15,257 / 48.7 | 15,092 / 116.8 | +165 | +238 |
| moon-pprof-wasm.wasm | -O2 | 477,183 / 558.7 | 471,190 / 755.0 | 478,382 / 1,014.4 | -7,192 | -7,119 |
| moon-pprof-wasm-gc.wasm | -O2 | 135,682 / 270.5 | 133,898 / 298.5 | 149,127 / 946.5 | -15,229 | -15,156 |
| moonbit-kernel-wasm.wasm | -Oz | 7,388 / 45.7 | 7,312 / 39.8 | 6,928 / 71.2 | +384 | +455 |
| moonbit-kernel-wasmgc.wasm | -Oz | 4,344 / 46.8 | 4,315 / 24.8 | 4,180 / 52.7 | +135 | +206 |
| moonbit-self-cli-wasm.wasm | -Oz | 272,919 / 812.7 | 270,563 / 892.4 | 287,204 / 776.5 | -16,641 | -16,570 |
| moonbit-self-lib-wasmgc.wasm | -Oz | 145,772 / 525.7 | 144,069 / 599.9 | 150,256 / 555.1 | -6,187 | -6,116 |
| moon-tla-wasm.wasm | -Oz | 525,887 / 1,668.3 | 521,464 / 1,711.8 | 593,526 / 1,927.5 | -72,062 | -71,989 |
| moon-tla-wasm-gc.wasm | -Oz | 256,508 / 921.7 | 253,324 / 1,032.8 | 267,744 / 1,465.4 | -14,420 | -14,347 |
| moon-zk-wasm.wasm | -Oz | 349,396 / 944.8 | 347,364 / 1,029.0 | 381,247 / 895.9 | -33,883 | -33,810 |
| moon-zk-wasm-gc.wasm | -Oz | 14,478 / 63.4 | 14,393 / 54.6 | 14,814 / 144.2 | -421 | -348 |
| moon-pprof-wasm.wasm | -Oz | 416,901 / 1,203.5 | 412,719 / 1,218.0 | 443,862 / 1,197.0 | -31,143 | -31,070 |
| moon-pprof-wasm-gc.wasm | -Oz | 127,621 / 390.8 | 126,111 / 408.8 | 144,477 / 1,326.0 | -18,366 | -18,293 |

W21 passed `moon fmt --check`, four-target `moon check/test --deny-warn` (`wasm` 190/190, `wasm-gc` 190/190, `js` 190/190, `native` 191/191), `quickstart_verify.py` (`3.70 s`), `verify_component.py` (6 accepted / 10 rejected), `verify_validate.py` (`6,031 / 6,031` agreed across 266 suites), `verify_spec.py` (114/114 suites, `219,924 → 176,427 B`, `-19.78%`), `verify_interp.py` (58,007 passed, 70 legacy EH skipped, 0 failed; 69 real + 8,640 synthetic calls), `build_web.py` (5/5 `WEB_SMOKE_OK`), and `verify_external.py --community` (72/72 validated, 24/24 probes matched). Full `verify_corpus.py`, `verify_wat.py`, `verify_property.py` and headless Playwright were not re-run in W21 (historical results remain below).

## W21 V8 runtime

Intel(R) Core(TM) Ultra 9 275HX, Node v24.14.1, V8 13.6.233.17-node.44 (`demo/benchmark_runtime.mjs` with `MOON_BASELINE_CLI` set to W20 `d9c660f`). Same protocol as W19: standalone CLI (1 warm-up + 3 timed), cold compile+instantiate in fresh processes (1 discarded + 7 measured), hot batches on persistent instance (7 warm-up + 14 measured), checking every batch outside the timer. Cells show **bytes / CLI ms / cold ms / hot ms per batch**.

| Workload | Preset | W20 | W21 | v133 | Hot vs W20 | Hot vs v133 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | -O1 | 385,028 / 215.6 / 2.833 / 3.150 | 383,160 / 263.7 / 2.973 / 3.082 | 406,487 / 239.2 / 3.893 / 3.520 | -2.1% | -12.4% |
| moon-cel-gc | -O2 | 368,765 / 700.0 / 3.347 / 2.974 | 366,686 / 691.4 / 3.320 / 3.249 | 382,007 / 1,188.3 / 3.332 / 3.073 | +9.3% | +5.8% |
| moon-cel-gc | -Oz | 345,199 / 1,196.2 / 3.027 / 3.199 | 342,965 / 1,245.4 / 2.867 / 2.863 | 369,173 / 1,710.4 / 4.330 / 2.842 | -10.5% | +0.8% |
| moon-cel-linear | -O1 | 508,102 / 288.7 / 2.215 / 8.873 | 506,345 / 319.2 / 1.731 / 9.332 | 519,163 / 343.5 / 1.554 / 9.593 | +5.2% | -2.7% |
| moon-cel-linear | -O2 | 492,575 / 611.8 / 2.022 / 9.742 | 486,144 / 798.4 / 1.457 / 10.156 | 498,732 / 1,953.2 / 1.389 / 9.297 | +4.3% | +9.2% |
| moon-cel-linear | -Oz | 427,562 / 1,055.9 / 1.572 / 7.746 | 422,027 / 1,228.1 / 1.414 / 6.834 | 454,582 / 2,902.6 / 1.274 / 8.023 | -11.8% | -14.8% |
| mooncalc | -O1 | 619,480 / 457.7 / 6.165 / 2.561 | 617,494 / 442.9 / 7.289 / 3.088 | 635,156 / 451.3 / 7.428 / 2.766 | +20.6% | +11.6% |
| mooncalc | -O2 | 589,434 / 1,355.2 / 5.602 / 2.586 | 582,141 / 1,410.1 / 6.566 / 2.887 | 597,462 / 1,499.0 / 6.809 / 2.331 | +11.6% | +23.8% |
| mooncalc | -Oz | 561,136 / 2,385.5 / 6.152 / 2.299 | 556,066 / 2,445.8 / 6.384 / 2.035 | 580,829 / 1,823.7 / 6.150 / 2.053 | -11.5% | -0.9% |
| a3dfm | -O1 | 311,437 / 147.2 / 1.773 / 3.078 | 311,342 / 167.9 / 1.728 / 2.538 | 309,371 / 212.9 / 2.189 / 2.303 | -17.5% | +10.2% |
| a3dfm | -O2 | 291,297 / 367.6 / 2.365 / 2.213 | 286,912 / 495.3 / 1.745 / 2.044 | 293,911 / 928.8 / 1.608 / 2.682 | -7.6% | -23.8% |
| a3dfm | -Oz | 258,123 / 784.8 / 1.823 / 2.751 | 255,079 / 921.2 / 2.445 / 3.383 | 282,505 / 1,224.4 / 1.727 / 1.892 | +23.0% | +78.8% |
| moonflac | -O1 | 59,713 / 40.9 / 1.068 / 2.351 | 58,738 / 43.8 / 0.853 / 2.431 | 60,100 / 58.3 / 0.799 / 1.969 | +3.4% | +23.5% |
| moonflac | -O2 | 54,991 / 79.2 / 0.753 / 2.763 | 53,644 / 105.5 / 0.811 / 2.414 | 53,364 / 254.3 / 0.919 / 2.573 | -12.6% | -6.2% |
| moonflac | -Oz | 50,933 / 145.7 / 0.984 / 2.954 | 50,104 / 152.2 / 0.800 / 2.301 | 51,690 / 327.3 / 0.702 / 2.173 | -22.1% | +5.9% |
| kernel-wasm | -O1 | 9,101 / 19.5 / 0.300 / 4.286 | 9,098 / 19.8 / 0.379 / 5.501 | 8,509 / 28.5 / 0.381 / 4.254 | +28.4% | +29.3% |
| kernel-wasm | -O2 | 7,708 / 27.0 / 0.609 / 4.508 | 7,585 / 27.3 / 0.405 / 4.261 | 7,106 / 63.8 / 0.295 / 4.606 | -5.5% | -7.5% |
| kernel-wasm | -Oz | 7,388 / 31.7 / 0.326 / 4.914 | 7,312 / 33.6 / 0.329 / 4.951 | 6,928 / 72.1 / 0.306 / 5.129 | +0.8% | -3.5% |
| kernel-wasmgc | -O1 | 5,619 / 19.3 / 0.613 / 22.609 | 5,606 / 23.5 / 0.426 / 22.163 | 5,667 / 29.4 / 0.360 / 21.800 | -2.0% | +1.7% |
| kernel-wasmgc | -O2 | 4,326 / 26.7 / 0.412 / 21.482 | 4,295 / 23.6 / 0.316 / 22.036 | 4,282 / 48.4 / 0.396 / 20.375 | +2.6% | +8.2% |
| kernel-wasmgc | -Oz | 4,344 / 29.1 / 0.440 / 20.943 | 4,315 / 31.2 / 0.520 / 23.042 | 4,180 / 52.2 / 0.427 / 21.658 | +10.0% | +6.4% |

### W21 extended 6-process `-O2` V8 ablation & reverted `i32.or` experiment

Because single-process 14-batch timings exhibit noticeable V8 tier-up and OS scheduling variance, W21 evaluated `-O2` changes using 6 fresh Node processes × 24 warm-up + 24 timed batches per workload (rotating starting variant per process, taking the median across processes):

- **Reverted experiment (`i32.or` trap-guard merging at `-O2`)**: Folding `c1; if (result i32) [1] else [c2] end; if [unreachable] end` into `c1; c2; i32.or; if [unreachable] end` saved ~1.7 KB on `cutoff` and `MoonJLS`, but regressed V8 hot execution on `moonflac` (`+14.53%` vs Batch 1 / `+6.09%` vs W20, `2.049 → 2.174 ms`), `moon-cel-gc` (`+3.64%` vs Batch 1), and `mooncalc` (`+3.37%` vs W20, `2.224 → 2.299 ms`). Reverted and replaced with **split short-circuit trap guards** (`c1; if [unreachable] end; c2; if [unreachable] end`), preserving short-circuiting and TurboFan compare-branch fusion.
- **Final W21 `-O2` 6-process extended V8 comparison** (all 7 workloads within `[-5.44%, +0.99%]` of W20):

| Workload | W20 ms | Final W21 ms | v133 ms | W21 vs W20 | W21 vs v133 |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 2.212 | 2.214 | 2.207 | +0.09% | +0.33% |
| moon-cel-linear | 6.815 | 6.860 | 6.745 | +0.66% | +1.70% |
| mooncalc | 1.520 | 1.535 | 1.496 | +0.99% | +2.60% |
| a3dfm | 1.361 | 1.287 | 1.266 | -5.44% | +1.62% |
| moonflac | 1.805 | 1.809 | 1.673 | +0.21% | +8.11% |
| kernel-wasm | 4.608 | 4.598 | 4.558 | -0.24% | +0.88% |
| kernel-wasmgc | 23.244 | 22.897 | 22.518 | -1.49% | +1.68% |

## W20 历史基线（2026-12-17，对应已发布 `0.11.0`）

W20 保持纯 MoonBit、零第三方根依赖和默认 `prune_unused_imports = false`。W19、W20、Binaryen v133 在同机 Windows x64 上从相同原件串行轮换复测（预热 1 次、计时 3 次取逐文件中位数之和，含启动与读写）。全 18 份输入在 `-O1` / `-O2` / `-Oz` 下的 54 份产物均与 W19 的 SHA-256 逐字节一致，同时三档总耗时均低于 Binaryen v133：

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

`-Oz` 保持 270,206 B 的 16 份总体积优势与外部 8/8 全胜。`-O2` 的通用边界判断合并试验曾让 cutoff 和 MoonJLS 分别减少 1,190 B 和 420 B，但六进程加长 V8 复测使 mooncalc 与 moon-cel GC 热执行中位数分别上升约 3.3% 和 3.9%，因此已撤回，未计入 W20 结果。

本轮通用提速包括增量函数验证、函数体长度与脏标记复用、候选尺寸估算、定长局部计数表、循环活跃分析优化、数组容量复用，以及 DCE/ICF 后的精确失效传播。规范优化样本为 `219,924 → 176,780 B`（较 W19 增加 13 B，已记录，未为其添加特判）。

## W19 fixed results

On 2026-12-17 we built W18 (`00027e7`) and W19 on Windows x64 with MoonBit 0.1.20261126. Both native CLIs kept `prune_unused_imports = false`. Each tool optimized the same original once for warm-up and three times in rotating order. Cells show file bytes and median wall time in ms, including startup and I/O. Other local regression work overlapped some timings. Deltas subtract v133. Core bytes exclude custom sections and their headers. The [eight external applications](external-corpus.md#w19-外部实测) include two separately scored additions.

| Input | Preset | W18 B / ms | W19 B / ms | v133 B / ms | Δ B | Δ core B |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm.wasm | -O1 | 9,101 / 19.7 | 9,101 / 19.3 | 8,509 / 26.2 | +592 | +556 |
| moonbit-kernel-wasmgc.wasm | -O1 | 5,619 / 21.8 | 5,619 / 21.6 | 5,667 / 24.7 | -48 | -84 |
| moonbit-self-cli-wasm.wasm | -O1 | 334,530 / 427.1 | 334,530 / 517.9 | 339,214 / 273.4 | -4,684 | -4,734 |
| moonbit-self-lib-wasmgc.wasm | -O1 | 169,833 / 200.2 | 169,833 / 228.1 | 174,119 / 171.4 | -4,286 | -4,336 |
| moon-tla-wasm.wasm | -O1 | 648,060 / 896.8 | 648,060 / 887.8 | 688,606 / 577.5 | -40,546 | -40,591 |
| moon-tla-wasm-gc.wasm | -O1 | 295,225 / 387.2 | 295,225 / 339.0 | 302,058 / 225.5 | -6,833 | -6,882 |
| moon-zk-wasm.wasm | -O1 | 433,636 / 425.8 | 433,636 / 400.4 | 445,573 / 295.2 | -11,937 | -11,981 |
| moon-zk-wasm-gc.wasm | -O1 | 17,947 / 25.5 | 17,947 / 25.3 | 17,968 / 29.8 | -21 | -69 |
| moon-pprof-wasm.wasm | -O1 | 511,466 / 491.6 | 511,466 / 472.0 | 521,731 / 336.0 | -10,265 | -10,312 |
| moon-pprof-wasm-gc.wasm | -O1 | 147,971 / 114.8 | 147,971 / 97.9 | 164,492 / 140.0 | -16,521 | -16,572 |
| moonbit-kernel-wasm.wasm | -O2 | 7,708 / 27.3 | 7,708 / 26.5 | 7,106 / 59.3 | +602 | +673 |
| moonbit-kernel-wasmgc.wasm | -O2 | 4,326 / 27.5 | 4,326 / 26.0 | 4,282 / 43.7 | +44 | +115 |
| moonbit-self-cli-wasm.wasm | -O2 | 312,016 / 866.0 | 312,016 / 908.9 | 314,985 / 777.2 | -2,969 | -2,898 |
| moonbit-self-lib-wasmgc.wasm | -O2 | 154,202 / 516.4 | 154,202 / 466.6 | 154,365 / 563.0 | -163 | -92 |
| moon-tla-wasm.wasm | -O2 | 618,282 / 1,852.5 | 618,282 / 1,713.4 | 636,485 / 1,648.7 | -18,203 | -18,130 |
| moon-tla-wasm-gc.wasm | -O2 | 274,092 / 1,012.5 | 274,092 / 1,099.0 | 274,549 / 1,152.2 | -457 | -384 |
| moon-zk-wasm.wasm | -O2 | 408,987 / 741.5 | 408,987 / 638.6 | 414,762 / 837.8 | -5,775 | -5,702 |
| moon-zk-wasm-gc.wasm | -O2 | 15,415 / 45.7 | 15,415 / 44.7 | 15,092 / 109.0 | +323 | +396 |
| moon-pprof-wasm.wasm | -O2 | 477,183 / 1,431.1 | 477,183 / 1,451.1 | 478,382 / 1,419.2 | -1,199 | -1,126 |
| moon-pprof-wasm-gc.wasm | -O2 | 135,682 / 549.3 | 135,682 / 400.1 | 149,127 / 1,063.9 | -13,445 | -13,372 |
| moonbit-kernel-wasm.wasm | -Oz | 7,408 / 44.1 | 7,388 / 44.3 | 6,928 / 76.3 | +460 | +531 |
| moonbit-kernel-wasmgc.wasm | -Oz | 4,374 / 36.7 | 4,344 / 36.3 | 4,180 / 57.7 | +164 | +235 |
| moonbit-self-cli-wasm.wasm | -Oz | 280,338 / 1,661.9 | 272,919 / 2,194.6 | 287,204 / 900.7 | -14,285 | -14,214 |
| moonbit-self-lib-wasmgc.wasm | -Oz | 146,303 / 815.4 | 145,772 / 773.6 | 150,256 / 656.1 | -4,484 | -4,413 |
| moon-tla-wasm.wasm | -Oz | 554,908 / 5,842.3 | 525,887 / 5,031.1 | 593,526 / 2,587.7 | -67,639 | -67,566 |
| moon-tla-wasm-gc.wasm | -Oz | 258,747 / 1,531.8 | 256,508 / 1,829.1 | 267,744 / 1,671.9 | -11,236 | -11,163 |
| moon-zk-wasm.wasm | -Oz | 356,358 / 1,681.1 | 349,396 / 1,696.8 | 381,247 / 1,034.8 | -31,851 | -31,778 |
| moon-zk-wasm-gc.wasm | -Oz | 14,662 / 68.9 | 14,478 / 66.5 | 14,814 / 147.2 | -336 | -263 |
| moon-pprof-wasm.wasm | -Oz | 429,462 / 1,988.4 | 416,901 / 2,327.1 | 443,862 / 1,360.8 | -26,961 | -26,888 |
| moon-pprof-wasm-gc.wasm | -Oz | 128,325 / 529.0 | 127,621 / 533.4 | 144,477 / 1,433.3 | -16,856 | -16,783 |

All 90 fixed and 72 external outputs passed MoonBit, wasm-tools 1.264.0 and V8 validation. W18 and W19 each matched all 54 probes. Binaryen matched 48, with six export identity differences across the two kernels. The four MoonBit targets passed checks and tests with warnings denied (181 each on wasm, wasm-gc and JS, 182 on native). The quickstart and five Node web smoke cases passed. Browser results below are historical.

The pinned spec snapshot passed all 114 Core and GC optimizer suites under `-Oz --converge` (219,924 → 176,767 B). V8 matched 17,093 returns, 709 traps and 150 link failures including 93 in `core/imports.wast`, with nine module or action checks skipped. All 6,031 static decisions agreed. The interpreter passed 58,007 assertions with 70 legacy EH skips and zero failures, plus 69 real and 8,640 generated calls. Component checks accepted six and rejected ten. Historical property testing covered 5,000 inputs, 20,000 optimized outputs, 500 WAT round-trips and 328,000 result comparisons.

## W19 V8 runtime

Intel(R) Core(TM) Ultra 9 275HX, Node v24.14.1, V8 13.6.233.17-node.44. Set `MOON_BASELINE_CLI` to the W18 executable and run the [seven workloads in order](../README.md#3-本地测试与对拍). The [runtime driver](../demo/benchmark_runtime.mjs) ran after the optimizer was frozen, including the moonflac holdout. The original plus nine variants rotated within each workload. All 63 optimized SHA-256 digests matched the independent corpus runs. Each cell gives **bytes / CLI ms / cold ms / hot ms per batch**. Percentages compare the W19 hot median against each reference.

The standalone CLI measurement used one warm-up and three timed runs per variant. Cold samples measured only compilation and instantiation in fresh processes (one discarded, seven measured). Hot samples used a persistent instance (seven warm-up and fourteen measured batches). The driver checks every batch against the original outside the timer. Batch sizes are eight five-case sweeps for CEL, 32 SUM/reset/edit sequences for mooncalc, 32 command/digest/query sequences for a3dfm, 512 calls per kernel and 256 frame decodes for moonflac. JS calls, copying and callbacks are included. Adding per-batch times would give an arbitrary weighting.

| Workload | Preset | W18 | W19 | v133 | Hot vs W18 | Hot vs v133 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | -O1 | 385,028 / 365.0 / 2.424 / 3.640 | 385,028 / 397.5 / 2.371 / 3.018 | 406,487 / 253.1 / 2.924 / 3.747 | -17.1% | -19.5% |
| moon-cel-gc | -O2 | 368,765 / 886.4 / 2.264 / 2.940 | 368,765 / 919.7 / 2.159 / 2.710 | 382,007 / 1,317.6 / 2.903 / 3.267 | -7.8% | -17.0% |
| moon-cel-gc | -Oz | 347,355 / 1,656.1 / 2.617 / 3.457 | 345,199 / 1,724.7 / 2.143 / 3.500 | 369,173 / 1,821.9 / 2.544 / 3.088 | +1.2% | +13.3% |
| moon-cel-linear | -O1 | 508,102 / 316.6 / 1.516 / 7.233 | 508,102 / 329.2 / 1.321 / 6.893 | 519,163 / 334.2 / 1.308 / 7.535 | -4.7% | -8.5% |
| moon-cel-linear | -O2 | 492,575 / 645.5 / 1.111 / 7.088 | 492,575 / 763.0 / 1.118 / 6.732 | 498,732 / 2,076.9 / 1.175 / 7.056 | -5.0% | -4.6% |
| moon-cel-linear | -Oz | 458,950 / 1,597.9 / 1.098 / 7.100 | 427,562 / 1,474.2 / 1.112 / 7.187 | 454,582 / 2,895.9 / 1.062 / 6.740 | +1.2% | +6.6% |
| mooncalc | -O1 | 619,480 / 532.3 / 5.765 / 1.986 | 619,480 / 557.1 / 5.936 / 2.103 | 635,156 / 448.9 / 6.175 / 2.309 | +5.9% | -8.9% |
| mooncalc | -O2 | 589,434 / 1,403.8 / 5.510 / 2.088 | 589,434 / 1,323.7 / 5.367 / 1.931 | 597,462 / 1,466.2 / 5.609 / 2.168 | -7.5% | -10.9% |
| mooncalc | -Oz | 568,480 / 2,658.7 / 6.010 / 2.037 | 561,136 / 2,631.6 / 5.363 / 2.033 | 580,829 / 1,790.1 / 5.866 / 2.151 | -0.2% | -5.5% |
| a3dfm | -O1 | 311,437 / 190.5 / 1.580 / 1.410 | 311,437 / 180.9 / 1.540 / 1.340 | 309,371 / 215.7 / 1.510 / 1.567 | -4.9% | -14.5% |
| a3dfm | -O2 | 291,297 / 406.2 / 1.407 / 1.378 | 291,297 / 407.7 / 1.379 / 1.282 | 293,911 / 924.1 / 1.400 / 1.418 | -7.0% | -9.6% |
| a3dfm | -Oz | 258,689 / 1,447.5 / 1.477 / 1.561 | 258,123 / 1,372.9 / 1.698 / 1.554 | 282,505 / 1,210.0 / 1.415 / 1.443 | -0.4% | +7.7% |
| moonflac | -O1 | 59,713 / 43.1 / 0.612 / 1.720 | 59,713 / 38.9 / 0.607 / 1.677 | 60,100 / 53.8 / 0.542 / 1.811 | -2.5% | -7.4% |
| moonflac | -O2 | 54,991 / 103.7 / 0.509 / 1.691 | 54,991 / 96.0 / 0.540 / 1.648 | 53,364 / 252.0 / 0.564 / 1.734 | -2.5% | -5.0% |
| moonflac | -Oz | 51,540 / 165.3 / 0.530 / 1.684 | 50,933 / 160.5 / 0.541 / 1.702 | 51,690 / 333.1 / 0.519 / 1.722 | +1.1% | -1.1% |
| kernel-wasm | -O1 | 9,101 / 19.9 / 0.357 / 2.833 | 9,101 / 17.2 / 0.365 / 2.758 | 8,509 / 22.7 / 0.326 / 2.803 | -2.7% | -1.6% |
| kernel-wasm | -O2 | 7,708 / 22.0 / 0.316 / 2.744 | 7,708 / 22.8 / 0.475 / 2.737 | 7,106 / 51.8 / 0.313 / 2.745 | -0.3% | -0.3% |
| kernel-wasm | -Oz | 7,408 / 35.0 / 0.301 / 2.719 | 7,388 / 32.3 / 0.351 / 2.858 | 6,928 / 59.3 / 0.330 / 2.913 | +5.1% | -1.9% |
| kernel-wasmgc | -O1 | 5,619 / 16.1 / 0.346 / 17.316 | 5,619 / 16.7 / 0.372 / 17.449 | 5,667 / 21.8 / 0.351 / 17.599 | +0.8% | -0.9% |
| kernel-wasmgc | -O2 | 4,326 / 23.1 / 0.344 / 17.550 | 4,326 / 20.9 / 0.362 / 17.301 | 4,282 / 41.3 / 0.330 / 16.869 | -1.4% | +2.6% |
| kernel-wasmgc | -Oz | 4,374 / 27.8 / 0.354 / 17.242 | 4,344 / 25.4 / 0.378 / 17.487 | 4,180 / 44.5 / 0.323 / 17.592 | +1.4% | -0.6% |

W19 adds two size-only transformations. It combines canonical booleans when the second operand is safe to evaluate and outlines repeated void branches with read-only local captures. On all 18 inputs, the W19 and W18 output hashes matched for both `-O1` and `-O2`. Hot timings for identical binaries vary between runs. All seven W19 `-O2` hot medians were lower in this sample. The `-Oz` linear CEL hot median rose from 7.100 to 7.187 ms. On the main 16 inputs W19 saved 103,357 bytes at `-Oz` and took 4.8% longer to optimize than W18. At `-Oz`, cutoff, MoonJLS and linear CEL now beat v133 by 464, 740 and 27,020 bytes respectively. Type payloads on the first two are still 332 and 145 bytes larger.

### W18 runtime diagnosis

All presets recognize unsigned power-of-two arithmetic, including the high bit. Zero multiplication requires a discardable operand. The GC pass looks back through a bounded single-result length expression, preserves its traps and writes, and checks the initializer against the element type using the exact float bits. The mooncalc slice now uses `i32.shl` and `array.new_default`. The two copy loops remain.

At `-O2`, private loop callees with multiple sites can have up to 32 instructions, four parameters and four locals. The additional growth allowance is 48 B per such site and 64 B for single-site helpers, capped at 96 B per caller and 512 B per module above the existing byte model. DCE, index changes and subsequent rewrites affect final file sizes. The linear fill loop now contains the capacity check.

The old GC scalar pass ran before private inlining, when the container still crossed a call boundary. Moving it after inlining at `-O2` exposes aliases and writes. Single-definition aliases share local slots, with the update emitted at the original store after value evaluation. A bounded stack scan accepts balanced intervening operations. Unknown uses, escaping values, packed fields and reads outside the definition's scope block replacement. The GC kernel now keeps the array and length in locals. Point objects still enter the array.

Four of seven W18 hot medians fell relative to W17. Only linear CEL beat v133 in this run. The differences vary within a process. For mooncalc the first and last seven timed medians were 1.930 / 1.816 ms (W17), 2.216 / 1.829 ms (W18) and 1.927 / 1.806 ms (v133). For moonflac W18 went from 1.698 to 1.867 ms while v133 went from 1.736 to 1.666 ms. The mooncalc instruction changes alone do not establish a sustained speedup.

For a separate sensitivity check, three new Node processes each rotated only the three hash-matched `-O2` outputs. Each ran 30 warm-up and 30 timed batches per variant at the original batch sizes, with the starting tool offset by process. Each batch was checked in full. Cells show the three process medians in ms in launch order. Percentages compare the median of those three medians. These diagnostics are separate from the main table.

| Workload | W17 | W18 | v133 | W18 vs W17 | W18 vs v133 |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | 2.373 / 2.048 / 2.136 | 2.396 / 1.997 / 2.104 | 2.330 / 1.969 / 2.059 | -1.5% | +2.2% |
| moon-cel-linear | 6.769 / 6.895 / 6.656 | 6.966 / 7.020 / 6.748 | 6.879 / 6.813 / 6.507 | +2.9% | +2.2% |
| mooncalc | 1.795 / 1.706 / 1.789 | 1.786 / 1.664 / 1.904 | 1.743 / 1.654 / 1.906 | -0.2% | +2.5% |
| a3dfm | 1.271 / 1.215 / 1.218 | 1.255 / 1.208 / 1.230 | 1.201 / 1.176 / 1.164 | +1.0% | +4.6% |
| kernel-wasm | 2.775 / 2.892 / 2.715 | 2.745 / 3.079 / 2.665 | 2.803 / 2.825 / 2.643 | -1.1% | -2.1% |
| kernel-wasmgc | 17.343 / 18.680 / 16.917 | 17.266 / 18.400 / 16.915 | 17.164 / 18.366 / 16.662 | -0.4% | +0.6% |
| moonflac | 1.611 / 1.840 / 1.589 | 1.665 / 1.739 / 1.627 | 1.630 / 1.787 / 1.628 | +3.3% | +2.2% |

A separate Node inspector run requested a 200 µs sampling interval. The counts below refer to guest samples and static instructions from `wasm-tools print`. The profiler included the result checks, which were outside the benchmark timer. Function indices are local to each binary. Static counts do not measure dynamic execution frequency or isolate a causal pass.

- **mooncalc.** W18 function 1427 accounted for 105 of 962 guest samples. Its slice now has the same three shifts, two default allocations, two loops and four direct calls as v133 function 1393. Copying and string conversions remain. The application also performs formula evaluation and incremental edits. In the longer runs W18 was close to W17, and the short-run gap narrowed substantially.
- **a3dfm.** The hottest W18 function (613) took 265 of 953 guest samples. It still has three loops and 59 direct calls, down from 72 in W17 function 614. The four-loop helper (33) accounted for another 176. Fewer call sites have not eliminated the work in these loops. v133 was faster in all three longer runs.
- **CEL.** W18 GC samples spread across functions 4, 161 and 42. The leading v133 body (39) spans 67 loops and 1,550 static calls. Small-call inlining does not reproduce that layout. In linear CEL, functions 133, 129 and 14 accounted for 614 of 1,143 W18 guest samples. The first two retain their W17 shift and call counts. The short-run lead over v133 reversed in all three longer runs.
- **Kernels.** The hot linear functions now both contain two loops and 33 direct calls. In the GC hot function W17 → W18 static counts fell from two to one struct allocation, 14 to three field reads and three to zero field writes. The remaining counts match v133. Its dynamic point allocations and array accesses remain in the loop. The small timing differences vary between runs.
- **moonflac (holdout).** W18 functions 39 and 38 accounted for 276 of 757 guest samples. Their combined static call count fell from 132 to 128, while struct allocations in those bodies rose from 15 to 19. Inlining can move instructions into the sampled body. Across the module W18 and v133 both contain nine i32 multiplies and 112 shifts, but W18 retains 1,564 field reads versus 1,449. PCM callbacks and host-side result construction also contribute to the measured batch. The longer-run ranking changed with the process. No tuning followed the holdout.

## W17 fixed results

On 2026-12-16 the Windows x64 native release CLIs for W16 (`d306262`), W17 and Binaryen v133 ran serially on the ten W10 inputs. All W17 benchmarks below use the default import policy unless explicitly labeled. Each preset had one warm-up followed by three rotating measurements. CLI times include startup and I/O. Deltas compare W17 with v133, including or excluding framed custom sections. [External results](external-corpus.md#w17-外部实测) use the same protocol. The two new applications are separate from the 16-file comparison.

| Input | Preset | W16 B / ms | W17 B / ms | v133 B / ms | Δ B | Δ core B |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm.wasm | -O1 | 9,146 / 14.5 | 9,101 / 15.2 | 8,509 / 20.0 | +592 | +556 |
| moonbit-kernel-wasmgc.wasm | -O1 | 5,645 / 14.0 | 5,625 / 14.3 | 5,667 / 16.7 | -42 | -78 |
| moonbit-self-cli-wasm.wasm | -O1 | 339,701 / 141.0 | 334,540 / 176.3 | 339,214 / 207.1 | -4,674 | -4,724 |
| moonbit-self-lib-wasmgc.wasm | -O1 | 171,458 / 81.0 | 169,927 / 104.4 | 174,119 / 107.6 | -4,192 | -4,242 |
| moon-tla-wasm.wasm | -O1 | 665,445 / 278.6 | 648,070 / 357.9 | 688,606 / 447.0 | -40,536 | -40,581 |
| moon-tla-wasm-gc.wasm | -O1 | 298,684 / 146.5 | 295,364 / 191.2 | 302,058 / 183.3 | -6,694 | -6,743 |
| moon-zk-wasm.wasm | -O1 | 441,850 / 163.2 | 433,648 / 196.7 | 445,573 / 245.0 | -11,925 | -11,969 |
| moon-zk-wasm-gc.wasm | -O1 | 18,094 / 17.4 | 17,959 / 19.1 | 17,968 / 24.0 | -9 | -57 |
| moon-pprof-wasm.wasm | -O1 | 517,164 / 214.4 | 511,475 / 259.6 | 521,731 / 281.0 | -10,256 | -10,303 |
| moon-pprof-wasm-gc.wasm | -O1 | 148,621 / 89.8 | 148,115 / 89.1 | 164,492 / 110.4 | -16,377 | -16,428 |
| moonbit-kernel-wasm.wasm | -O2 | 7,679 / 25.3 | 7,679 / 22.8 | 7,106 / 52.4 | +573 | +644 |
| moonbit-kernel-wasmgc.wasm | -O2 | 4,471 / 19.4 | 4,471 / 21.6 | 4,282 / 38.1 | +189 | +260 |
| moonbit-self-cli-wasm.wasm | -O2 | 311,695 / 394.9 | 311,695 / 385.1 | 314,985 / 596.8 | -3,290 | -3,219 |
| moonbit-self-lib-wasmgc.wasm | -O2 | 153,727 / 311.4 | 153,727 / 307.2 | 154,365 / 455.6 | -638 | -567 |
| moon-tla-wasm.wasm | -O2 | 620,871 / 808.0 | 617,970 / 939.0 | 636,485 / 1,337.5 | -18,515 | -18,442 |
| moon-tla-wasm-gc.wasm | -O2 | 274,503 / 596.7 | 273,476 / 588.0 | 274,549 / 958.6 | -1,073 | -1,000 |
| moon-zk-wasm.wasm | -O2 | 408,698 / 425.0 | 408,698 / 497.3 | 414,762 / 741.7 | -6,064 | -5,991 |
| moon-zk-wasm-gc.wasm | -O2 | 15,282 / 44.6 | 15,282 / 46.0 | 15,092 / 109.0 | +190 | +263 |
| moon-pprof-wasm.wasm | -O2 | 476,879 / 703.2 | 476,879 / 742.6 | 478,382 / 1,185.7 | -1,503 | -1,430 |
| moon-pprof-wasm-gc.wasm | -O2 | 135,936 / 276.6 | 135,936 / 275.2 | 149,127 / 908.5 | -13,191 | -13,118 |
| moonbit-kernel-wasm.wasm | -Oz | 7,466 / 38.3 | 7,430 / 40.2 | 6,928 / 64.6 | +502 | +573 |
| moonbit-kernel-wasmgc.wasm | -Oz | 4,388 / 28.4 | 4,374 / 25.7 | 4,180 / 45.4 | +194 | +265 |
| moonbit-self-cli-wasm.wasm | -Oz | 281,794 / 1,103.1 | 280,353 / 1,044.3 | 287,204 / 775.8 | -6,851 | -6,780 |
| moonbit-self-lib-wasmgc.wasm | -Oz | 146,752 / 621.8 | 146,534 / 603.2 | 150,256 / 590.3 | -3,722 | -3,651 |
| moon-tla-wasm.wasm | -Oz | 560,923 / 2,704.0 | 554,921 / 2,907.6 | 593,526 / 2,030.7 | -38,605 | -38,532 |
| moon-tla-wasm-gc.wasm | -Oz | 260,395 / 1,126.4 | 258,971 / 1,140.3 | 267,744 / 1,470.8 | -8,773 | -8,700 |
| moon-zk-wasm.wasm | -Oz | 358,142 / 1,190.6 | 356,380 / 1,339.1 | 381,247 / 946.4 | -24,867 | -24,794 |
| moon-zk-wasm-gc.wasm | -Oz | 14,731 / 62.5 | 14,676 / 66.2 | 14,814 / 136.3 | -138 | -65 |
| moon-pprof-wasm.wasm | -Oz | 431,912 / 1,557.9 | 429,511 / 1,482.2 | 443,862 / 1,231.6 | -14,351 | -14,278 |
| moon-pprof-wasm-gc.wasm | -Oz | 129,150 / 447.0 | 128,831 / 443.0 | 144,477 / 1,264.0 | -15,646 | -15,573 |

The root package imports only MoonBit core. The CLI retains its existing async dependency.

All presets retain unused imports by default. In `core/imports.wast` line 137, the module never calls `test.unknown`, but linking must still fail when the function is missing. Use `opt --prune-unused-imports` or `opt_config(prune_unused_imports=true)` only in a closed deployment where the host satisfies every original import and lookups have no observable side effects. Pruning can suppress link errors. It requires module DCE.

In a [separate comparison](external-corpus.md#字符串导入与可达性), pruning unused string constant imports saved 856 B on MoonLean GC and 783 B on mooncalc GC at `-O1`. At both `-O2` and `-Oz`, it saved 899 B and 829 B respectively. These whole-file savings include 7 B and 3 B in shorter code after reindexing.

The import pass remaps all five spaces, including active segments, addresses, catch tags and name maps. Earlier module rewrites can rebuild names from only module and function names. Opaque retained sections block import pruning and index packing. The O1 guard also suppresses earlier type or function removal. Code offsets in opaque metadata can still change.

The final size guard compares the entire encoded candidate. Late coalescing limits the dense interference matrix to 512 KiB per function. Only size-oriented presets and O1 pool repeated integer literals into private immutable globals. O2 keeps the literals inline. [Large function and section breakdown](external-corpus.md#线性-moon-cel-的大函数)

Before the link fix, W17 replayed 5,000 generated modules, 20,000 optimizations and 500 WAT round-trips. All passed three validators and 328,000 runtime comparisons.

After the fix, the static oracle agreed on 6,031 binaries across 266 suites. The default `-Oz --converge` [optimizer oracle](../demo/verify_spec.py) passed all 114 Core and GC suites. V8 matched 17,093 returns, 709 traps and 150 link failures, including all 93 in `core/imports.wast`. It skipped nine module or action checks. The interpreter passed 58,007 assertions with 70 legacy EH skips and zero failures, plus 69 real calls and 8,640 synthetic calls. Component checks accepted four and rejected ten. Node smoke-tested the four web fixtures. The browser and full WAT suite results below are historical.

## W17 V8 runtime

The [runtime benchmark](../demo/benchmark_runtime.mjs) ran on Windows x64, Intel Core Ultra 9 275HX, Node 24.14.1, V8 13.6.233.17-node.44. Build `moon build --target native --release cmd/main`, put Binaryen v133 on PATH and stage the [pinned applications](external-corpus.md). Run `node demo/benchmark_runtime.mjs > demo/out/runtime.json`. The optional first argument replaces `demo/out/w11-external`. Additional arguments select workloads by the names below. The JSON records input and output digests, the CLI digest, every measured sample and the medians.

- CLI wall time includes process startup and file I/O. The six optimizations start from the same original, with one warm-up and three measured runs rotating the first variant. Every output must match its warm-up hash and reproduce a batch of original results. a3dfm keeps its license. The Binaryen flags are `--all-features --disable-custom-descriptors --disable-compact-imports`. These CLI samples are independent of the three-tool corpus run.
- Cold time covers async `WebAssembly.compile` plus `WebAssembly.instantiate` in a fresh Node process for each observation. One discarded cycle precedes seven rotating cycles. Process startup, file reads, host setup and the result check are outside the timer. The first workload result must match the original after every instantiation. V8 may defer compilation to first use.
- Hot time covers one batch on a reused instance. Seven warm-up cycles precede fourteen measured cycles rotating all seven variants. Results are compared item by item after each batch. JS calls, callbacks and copying returned data are included. The two CEL targets run eight sweeps of five arena cases at five iterations each. mooncalc runs 32 sets of SUM, reset and incremental edit with JS string builtins. a3dfm runs 32 reset/spawn/digest/query sequences. moonflac decodes the stereo frame 256 times including every PCM callback. The linear and GC kernels execute 512 calls of `sum_weighted` and `gc_point_score` respectively, cycling through 4096–4127.
- Medians are per workload. Batch sizes and host costs differ, so adding hot times would give an arbitrary workload mix. The runtime checks cover the specified calls. Separate corpus checks also test malformed inputs and exported function identity.

| Workload | Variant | Bytes | CLI ms | Cold ms | Hot batch ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| moon-cel-gc | original | 484,793 | — | 2.729 | 3.120 |
| moon-cel-gc | moon-O1 | 385,164 | 229.7 | 2.158 | 2.721 |
| moon-cel-gc | v133-O1 | 406,487 | 225.1 | 2.760 | 2.762 |
| moon-cel-gc | moon-O2 | 368,882 | 611.5 | 1.966 | 2.489 |
| moon-cel-gc | v133-O2 | 382,007 | 1,145.4 | 2.475 | 2.364 |
| moon-cel-gc | moon-Oz | 348,357 | 1,115.6 | 1.919 | 2.515 |
| moon-cel-gc | v133-Oz | 369,173 | 1,541.2 | 2.540 | 2.414 |
| moon-cel-linear | original | 647,344 | — | 1.355 | 7.912 |
| moon-cel-linear | moon-O1 | 508,118 | 258.8 | 1.094 | 7.483 |
| moon-cel-linear | v133-O1 | 519,163 | 320.4 | 1.185 | 7.150 |
| moon-cel-linear | moon-O2 | 492,273 | 556.0 | 1.086 | 6.839 |
| moon-cel-linear | v133-O2 | 498,732 | 1,816.5 | 1.044 | 6.803 |
| moon-cel-linear | moon-Oz | 458,964 | 1,286.0 | 1.042 | 6.874 |
| moon-cel-linear | v133-Oz | 454,582 | 2,604.5 | 0.982 | 6.526 |
| mooncalc | original | 737,603 | — | 6.149 | 2.288 |
| mooncalc | moon-O1 | 619,595 | 442.5 | 5.616 | 2.146 |
| mooncalc | v133-O1 | 635,156 | 421.3 | 5.826 | 2.101 |
| mooncalc | moon-O2 | 590,121 | 1,107.9 | 5.148 | 1.908 |
| mooncalc | v133-O2 | 597,462 | 1,387.0 | 5.478 | 1.787 |
| mooncalc | moon-Oz | 568,866 | 2,052.0 | 5.293 | 1.815 |
| mooncalc | v133-Oz | 580,829 | 1,652.3 | 5.318 | 1.788 |
| a3dfm | original | 413,980 | — | 1.642 | 1.625 |
| a3dfm | moon-O1 | 311,472 | 182.8 | 1.413 | 1.639 |
| a3dfm | v133-O1 | 309,371 | 207.2 | 1.440 | 1.538 |
| a3dfm | moon-O2 | 290,923 | 370.0 | 1.375 | 1.460 |
| a3dfm | v133-O2 | 293,911 | 882.4 | 1.330 | 1.348 |
| a3dfm | moon-Oz | 258,682 | 1,254.1 | 1.428 | 1.524 |
| a3dfm | v133-Oz | 282,505 | 1,138.0 | 1.258 | 1.365 |
| moonflac | original | 66,766 | — | 0.648 | 1.779 |
| moonflac | moon-O1 | 59,752 | 39.6 | 0.597 | 1.693 |
| moonflac | v133-O1 | 60,100 | 54.9 | 0.567 | 1.788 |
| moonflac | moon-O2 | 54,747 | 89.1 | 0.523 | 1.854 |
| moonflac | v133-O2 | 53,364 | 243.2 | 0.524 | 1.650 |
| moonflac | moon-Oz | 51,551 | 149.2 | 0.510 | 1.758 |
| moonflac | v133-Oz | 51,690 | 311.5 | 0.543 | 1.661 |
| kernel-wasm | original | 10,285 | — | 0.343 | 2.679 |
| kernel-wasm | moon-O1 | 9,101 | 19.4 | 0.328 | 2.683 |
| kernel-wasm | v133-O1 | 8,509 | 21.0 | 0.303 | 2.694 |
| kernel-wasm | moon-O2 | 7,679 | 21.2 | 0.312 | 2.747 |
| kernel-wasm | v133-O2 | 7,106 | 51.1 | 0.287 | 2.656 |
| kernel-wasm | moon-Oz | 7,430 | 34.6 | 0.300 | 2.669 |
| kernel-wasm | v133-Oz | 6,928 | 61.1 | 0.290 | 2.687 |
| kernel-wasmgc | original | 5,988 | — | 0.393 | 14.662 |
| kernel-wasmgc | moon-O1 | 5,625 | 18.6 | 0.319 | 14.799 |
| kernel-wasmgc | v133-O1 | 5,667 | 20.9 | 0.334 | 14.847 |
| kernel-wasmgc | moon-O2 | 4,471 | 24.4 | 0.325 | 14.524 |
| kernel-wasmgc | v133-O2 | 4,282 | 38.5 | 0.324 | 14.185 |
| kernel-wasmgc | moon-Oz | 4,374 | 26.9 | 0.323 | 14.488 |
| kernel-wasmgc | v133-Oz | 4,180 | 43.3 | 0.311 | 14.500 |

### W17 runtime diagnosis

At `-O2`, all seven hot batch medians exceeded v133 by 0.5% to 12.3%. The largest gap was moonflac (1.854 vs 1.650 ms). Its first and last seven timed batches had medians of 1.723 and 2.014 ms for W17 versus 1.634 and 1.656 ms for v133. The timings still varied after warm-up. On mooncalc the default output was 7,341 B smaller than v133 and started 0.330 ms faster, but hot batches took 6.8% longer. The separate import-pruning comparison measured size and checked results only. It cannot establish a runtime effect.

#### Historical diagnostics before the link fix

These measurements used the earlier W17 pipeline with import pruning enabled. A separate diagnostic reused the frozen `-O2` outputs, alternating W17 and v133 for 28 warm-up and 28 timed batches of the same sizes. Below are paired medians in ms, W17 / v133. Each column starts a separate Node process. Timing variation between processes is large, especially for the kernels.

| Workload | Default V8 | `--liftoff-only` | `--no-liftoff` |
| --- | ---: | ---: | ---: |
| moon-cel-gc | 2.906 / 2.893 | 5.533 / 5.317 | 2.280 / 2.135 |
| mooncalc | 2.392 / 2.182 | 5.282 / 4.809 | 1.807 / 1.653 |
| kernel-wasm | 4.077 / 3.835 | 12.508 / 9.904 | 5.804 / 2.938 |
| kernel-wasmgc | 19.580 / 18.331 | 21.762 / 22.287 | 17.448 / 17.146 |

A further split ran the original and both outputs for 30 warm-up and 30 measured rotations, checking the entire batch. With 64 calls per CEL case, W17 / v133 medians for IDs 0 through 4 were 4.588 / 4.531, 3.218 / 3.282, 4.041 / 4.298, 2.081 / 2.074 and 3.099 / 2.972 ms. The largest observed lead for v133 in that split was case 4. With 128 calls to SUM, mooncalc took 1.676 / 1.657 ms. With 128 reset/edit pairs it took 5.443 / 5.560 ms. The combined mooncalc gap did not persist uniformly when the operations were isolated.

CPU sampling via Node's inspector (200 µs requested interval) and `wasm-tools print` locate the following differences. They identify hot paths and plausible costs. They do not isolate a single causal pass.

- CEL execution is sensitive to warm-up and inlining. The default longer run narrowed the gap to 0.4%. W17 spends time across functions 42, 4 and 161, while v133's hottest function 39 has 67 loops and 1,550 static calls. Direct index matching would compare different bodies.
- The largest mooncalc Wasm sample counts were in the string slice/copy loops, W17 function 1428 and v133 function 1393. W17 multiplies the length by two and uses a zero initializer with `array.new`. v133 uses a shift and `array.new_default`. Both have two loops and four static calls. The mixed workload gap survives both single-tier runs. There is no evidence that the removed string imports cause a per-call penalty.
- Linear kernel samples concentrate in function 27 on both sides. W17 calls helper 33 from the fill loop. v133 inlines the capacity check. The GC kernel spends nearly all guest time in functions 5 / 4. W17 retains an extra `struct.new` for the container and reads its fields inside the loop, while v133 keeps the array and length in locals. The gap changes sign with Liftoff alone.

## Sprint W16 same-host measurements

On 2026-12-15 the Windows x64 native release builds of W15 (`9058f54`), W16 and Binaryen v133 processed the same pinned files. Each tool warmed up once per file and preset. Serial runs rotated the first tool five times on the [fixed set](../demo/benchmark_rotating.py) and three times on the [external set](external-corpus.md#同机结果). Times sum unrounded per-file medians including startup and I/O. Validation and probes ran outside timing. Binaryen used `--all-features --disable-custom-descriptors --disable-compact-imports`. Differences are W16 minus v133. Wins count complete files. Core excludes all Custom sections with their framing on both sides.

| Group | W15 B / ms | W16 B / ms | v133 B / ms | Δ B | Δ core B | Time vs v133 | W / L |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 · Fixed 10 | 2,932,204 / 1,051.0 | 2,615,808 / 1,382.1 | 2,667,937 / 1,748.7 | -52,129 | -52,585 | -20.97% | 7 / 3 |
| -O1 · External 6 | 2,454,843 / 957.7 | 2,155,459 / 1,427.3 | 2,164,419 / 1,500.0 | -8,960 | -9,238 | -4.85% | 3 / 3 |
| -O1 · All 16 | 5,387,047 / 2,008.7 | 4,771,267 / 2,809.4 | 4,832,356 / 3,248.7 | -61,089 | -61,823 | -13.52% | 10 / 6 |
| -O2 · Fixed 10 | 2,409,741 / 4,635.0 | 2,409,741 / 4,189.9 | 2,449,135 / 6,550.5 | -39,394 | -38,672 | -36.04% | 7 / 3 |
| -O2 · External 6 | 2,021,778 / 4,585.9 | 2,021,778 / 4,353.2 | 2,035,139 / 7,031.9 | -13,361 | -13,049 | -38.09% | 3 / 3 |
| -O2 · All 16 | 4,431,519 / 9,220.9 | 4,431,519 / 8,543.1 | 4,484,274 / 13,582.4 | -52,755 | -51,721 | -37.10% | 10 / 6 |
| -Oz · Fixed 10 | 2,198,156 / 10,399.3 | 2,195,653 / 9,814.6 | 2,294,238 / 9,009.4 | -98,585 | -97,863 | +8.94% | 8 / 2 |
| -Oz · External 6 | 1,915,515 / 9,869.3 | 1,913,446 / 8,962.1 | 1,942,808 / 9,390.1 | -29,362 | -29,050 | -4.56% | 3 / 3 |
| -Oz · All 16 | 4,113,671 / 20,268.7 | 4,109,099 / 18,776.7 | 4,237,046 / 18,399.5 | -127,947 | -126,913 | +2.05% | 11 / 5 |

The 16-file `-O1` deficit of 554,691 B became a 61,089 B lead. W16 took 800.7 ms longer than W15 in total but finished 13.52% faster than v133. External timing was closer at 4.85% faster, with individual losses on moon-cel GC, MoonLean and mooncalc. As in earlier runs, wall times depend on system load. The held-out moonflac decoder was run only after the pipeline was frozen. It trails by 165 B at `-O1` (125 B excluding Custom), 1,383 B at `-O2` and 170 B at `-Oz`.

### W16 diagnosis and implementation

Before tuning, Code accounted for 244,142 of the 263,811 B fixed core gap and 263,020 of the 286,626 B [external five-file gap](external-corpus.md#调参前的分段差值). The table shows W15 minus v133 at `-O1` including section framing. The common eight-byte header and sections with zero difference throughout are omitted. A separate named-function probe confirmed that v133 drops name by default. W16 keeps its `-O1` name policy. Custom costs 456 B on the fixed set and 278 B across all six external files. Both MoonBit CLIs keep a3dfm's license.

| Input | Type | Import | Function | Memory | Global | Export | Element | DataCount | Code | Data | Custom | Total | Core |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm | +10 | 0 | +8 | 0 | +14 | 0 | 0 | 0 | +1,122 | +34 | +36 | +1,224 | +1,188 |
| moonbit-kernel-wasmgc | +18 | 0 | +2 | +5 | 0 | 0 | 0 | 0 | +178 | 0 | +36 | +239 | +203 |
| moonbit-self-cli-wasm | +110 | 0 | +178 | 0 | +737 | 0 | +444 | -1 | +36,768 | +403 | +50 | +38,689 | +38,639 |
| moonbit-self-lib-wasmgc | +2,374 | 0 | +117 | +5 | +155 | 0 | +1 | 0 | +18,920 | 0 | +50 | +21,622 | +21,572 |
| moon-tla-wasm | +268 | 0 | +318 | 0 | +1,605 | 0 | +596 | -1 | +53,753 | +814 | +45 | +57,398 | +57,353 |
| moon-tla-wasm-gc | +3,739 | 0 | +181 | +5 | +404 | 0 | +8 | 0 | +32,856 | 0 | +49 | +37,242 | +37,193 |
| moon-zk-wasm | +177 | 0 | +279 | 0 | +686 | 0 | +528 | -1 | +35,058 | +604 | +44 | +37,375 | +37,331 |
| moon-zk-wasm-gc | +107 | 0 | +35 | +5 | 0 | 0 | 0 | 0 | +1,201 | 0 | +48 | +1,396 | +1,348 |
| moon-pprof-wasm | +147 | 0 | +309 | 0 | +1,167 | 0 | +538 | -1 | +53,308 | +627 | +47 | +56,142 | +56,095 |
| moon-pprof-wasm-gc | +1,551 | 0 | +82 | +5 | +271 | 0 | +2 | 0 | +10,978 | 0 | +51 | +12,940 | +12,889 |
| Total | +8,501 | 0 | +1,509 | +25 | +5,039 | 0 | +2,117 | -4 | +244,142 | +2,482 | +456 | +264,267 | +263,811 |

The one-round preset folds code, deduplicates types, converts GC array literals and forwards independent operands **before** dead-store elimination. The liveness sweep checks tees on loops and exceptional exits. Local packing, module DCE, a single identity-aware ICF pass, data optimization and index packing follow. The fast preset skips local CSE, CFG merge, graph coloring, inlining, convergence and outlining. It allows function packing with name, producers and license metadata, remaps known function names and skips that packing for unknown custom sections. The name writer supports module and function names, not arbitrary debug subsections. SIMD folding skips bodies without a matching operator.

All 16 `-O2` hashes match W15. The last linear `-Oz` pass can move independent arguments made from non-trapping integer operations below a producer. It checks local dependencies and stack height, revalidates the candidate and requires a strict size win. Seven linear files shrank by 4,572 B overall. All nine GC hashes match. Across both groups W16 saved 127,947 B at `-Oz` and took 2.05% longer than v133. Linear moon-cel Code fell from 377,644 to 376,959 B, still 18,163 B above v133. The full-file deficit is 19,512 B.

### W16 fixed results

| Input | Level | W15 B / ms | W16 B / ms | v133 B / ms | Δ B | Δ core B |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm | -O1 | 9,733 / 20.8 | 9,146 / 20.6 | 8,509 / 28.5 | +637 | +601 |
| moonbit-kernel-wasmgc | -O1 | 5,906 / 23.0 | 5,645 / 18.0 | 5,667 / 20.4 | -22 | -58 |
| moonbit-self-cli-wasm | -O1 | 377,903 / 130.7 | 339,701 / 157.9 | 339,214 / 221.0 | +487 | +437 |
| moonbit-self-lib-wasmgc | -O1 | 195,741 / 62.3 | 171,458 / 98.4 | 174,119 / 116.4 | -2,661 | -2,711 |
| moon-tla-wasm | -O1 | 746,004 / 288.7 | 665,445 / 359.4 | 688,606 / 468.8 | -23,161 | -23,206 |
| moon-tla-wasm-gc | -O1 | 339,300 / 100.5 | 298,684 / 168.6 | 302,058 / 187.6 | -3,374 | -3,423 |
| moon-zk-wasm | -O1 | 482,948 / 158.5 | 441,850 / 190.8 | 445,573 / 265.5 | -3,723 | -3,767 |
| moon-zk-wasm-gc | -O1 | 19,364 / 17.7 | 18,094 / 21.9 | 17,968 / 27.2 | +126 | +78 |
| moon-pprof-wasm | -O1 | 577,873 / 197.7 | 517,164 / 258.5 | 521,731 / 297.8 | -4,567 | -4,614 |
| moon-pprof-wasm-gc | -O1 | 177,432 / 51.1 | 148,621 / 87.9 | 164,492 / 115.4 | -15,871 | -15,922 |
| moonbit-kernel-wasm | -O2 | 7,679 / 23.6 | 7,679 / 25.2 | 7,106 / 52.8 | +573 | +644 |
| moonbit-kernel-wasmgc | -O2 | 4,471 / 21.8 | 4,471 / 21.7 | 4,282 / 40.4 | +189 | +260 |
| moonbit-self-cli-wasm | -O2 | 311,695 / 425.0 | 311,695 / 395.3 | 314,985 / 575.9 | -3,290 | -3,219 |
| moonbit-self-lib-wasmgc | -O2 | 153,727 / 343.8 | 153,727 / 319.0 | 154,365 / 456.8 | -638 | -567 |
| moon-tla-wasm | -O2 | 620,871 / 1,154.5 | 620,871 / 1,019.6 | 636,485 / 1,393.1 | -15,614 | -15,541 |
| moon-tla-wasm-gc | -O2 | 274,503 / 894.8 | 274,503 / 702.1 | 274,549 / 1,055.6 | -46 | +27 |
| moon-zk-wasm | -O2 | 408,698 / 628.7 | 408,698 / 534.0 | 414,762 / 771.0 | -6,064 | -5,991 |
| moon-zk-wasm-gc | -O2 | 15,282 / 53.0 | 15,282 / 48.5 | 15,092 / 119.9 | +190 | +263 |
| moon-pprof-wasm | -O2 | 476,879 / 775.2 | 476,879 / 823.0 | 478,382 / 1,118.0 | -1,503 | -1,430 |
| moon-pprof-wasm-gc | -O2 | 135,936 / 314.5 | 135,936 / 301.5 | 149,127 / 967.1 | -13,191 | -13,118 |
| moonbit-kernel-wasm | -Oz | 7,480 / 37.2 | 7,466 / 35.9 | 6,928 / 59.9 | +538 | +609 |
| moonbit-kernel-wasmgc | -Oz | 4,388 / 29.3 | 4,388 / 27.9 | 4,180 / 44.8 | +208 | +279 |
| moonbit-self-cli-wasm | -Oz | 282,287 / 1,169.6 | 281,794 / 1,136.8 | 287,204 / 793.3 | -5,410 | -5,339 |
| moonbit-self-lib-wasmgc | -Oz | 146,752 / 700.3 | 146,752 / 664.0 | 150,256 / 604.2 | -3,504 | -3,433 |
| moon-tla-wasm | -Oz | 561,561 / 3,445.9 | 560,923 / 3,133.1 | 593,526 / 2,177.1 | -32,603 | -32,530 |
| moon-tla-wasm-gc | -Oz | 260,395 / 1,281.2 | 260,395 / 1,176.3 | 267,744 / 1,539.4 | -7,349 | -7,276 |
| moon-zk-wasm | -Oz | 358,724 / 1,405.1 | 358,142 / 1,376.7 | 381,247 / 957.6 | -23,105 | -23,032 |
| moon-zk-wasm-gc | -Oz | 14,731 / 64.8 | 14,731 / 63.1 | 14,814 / 138.2 | -83 | -10 |
| moon-pprof-wasm | -Oz | 432,688 / 1,684.2 | 431,912 / 1,608.4 | 443,862 / 1,236.1 | -11,950 | -11,877 |
| moon-pprof-wasm-gc | -Oz | 129,150 / 581.7 | 129,150 / 592.4 | 144,477 / 1,458.7 | -15,327 | -15,254 |

### W16 equivalence checks

[verify_equiv](../equiv.mbt) validates the original and each serialized result on instantiation, then compares ordered export calls and global reads using fresh stores. The native [fixture test](../cmd/main/equiv_wbtest.mbt) checks 32 calls per kernel and five self-host GC checksums across three presets. All 207 comparisons also passed through `verify-equiv --script` with an empty child PATH. No V8, Binaryen or wasm-tools process participates in this path. [Negative tests](../equiv_test.mbt) cover mismatches, invalid inputs, fuel and opaque references. The comparison uses exact numeric bits and guest trap classes. It cannot establish identity across stores, host effects or equivalence beyond the supplied actions.

The root package also passed its equivalence tests in a standalone native module with no dependency declarations. The independent gates accepted 90/90 fixed and 54/54 external outputs with all three validators. W15 and W16 each matched 48/48 probes. Binaryen matched 42/48, with only the known kernel identity changes. The full interpreter rerun passed 58,007 assertions with 70 skips, plus 8,640 synthetic calls. Static validation agreed on 6,031 binaries. The component regression accepted four and rejected ten. Local reports under `demo/out/w16/` include `corpus.json`, `external.json`, `O1.json`, `O2.json`, `Oz.json`, `validate.json`, `component.json` and `interp.json`.

## Sprint W14 same-host measurements

On 2026-12-15, the W13 release CLI (`ea1e09b`, also the pre-edit binary), W14 and Binaryen v133 processed the ten SHA-256-pinned W10 inputs on Windows x64. [The rotating benchmark](../demo/benchmark_rotating.py) warms each CLI once, then rotates the first tool over five serial runs per input and preset. Sizes include all sections. Times sum per-input medians including startup and file I/O, excluding validation. Percentages use unrounded times. Binaryen flags were `--all-features --disable-custom-descriptors --disable-compact-imports`.

| Preset | W13 B / ms | W14 B / ms | v133 B / ms | Δ B vs W13 | Time vs W13 | Δ B vs v133 | Time vs v133 | Wins / losses |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | 2,932,204 / 1,832.7 | 2,932,204 / 1,824.9 | 2,667,937 / 2,111.1 | 0 | -0.42% | +264,267 | -13.56% | 0 / 10 |
| -O2 | 2,573,070 / 5,320.3 | 2,409,741 / 4,571.0 | 2,449,135 / 6,564.5 | -163,329 | -14.08% | -39,394 | -30.37% | 7 / 3 |
| -Oz | 2,198,156 / 13,288.0 | 2,198,156 / 13,174.1 | 2,294,238 / 9,843.4 | 0 | -0.86% | -96,082 | +33.84% | 8 / 2 |

W14 cuts **163,329 B** at `-O2` relative to W13. All ten shrink. The five linear files go from +81,648 to −25,898 B against v133 and the five GC files from +42,287 to −13,496 B. The kernels and GC zk remain larger by 573, 189 and 190 B respectively. GC TLA wins by 46 B. The historical v133 timing was 5,716.0 ms. W13 had measured 3,325.9 ms on December 13. CPU utilization read 93% just after the first run. We repeated the full comparison after the other CLI benchmarks and again after the V8 measurements. Load was variable throughout. The tables use the final run for `-O2`. The three independent sets used identical binaries, orders and output hashes. Each set was faster than v133.

| Run | W13 ms | W14 ms | v133 ms | vs v133 | W14 − 5,716 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 8,479.2 | 7,439.0 | 8,088.5 | -8.03% | +1,723.0 |
| 2 | 7,856.2 | 6,781.0 | 8,002.2 | -15.26% | +1,065.0 |
| 3 | 5,320.3 | 4,571.0 | 6,564.5 | -30.37% | -1,145.0 |

Only the last run met the absolute time target. The ten `-O1` and ten `-Oz` files match the W13 hashes. The quick preset keeps its one-pass budget. Across the separately timed fixed and external groups, `-O2` saves 52,755 B against v133 (10 wins in 16), and `-Oz` saves 123,375 B (11 wins). Both groups took longer than v133 at `-Oz` in this run.

[Corpus verification](../demo/verify_corpus.py) ran separately with `--reuse --repeat 1`. All 90 outputs passed MoonBit, V8 and wasm-tools 1.264.0. W13 and W14 each matched the original in 30/30 runtime comparisons. Binaryen matched 24/30. Both kernels returned matching values but lost distinct exported function identity under all three Binaryen presets. [External results](external-corpus.md) cover another 54 outputs including the held-out FLAC decoder. The ignored `demo/out/w14/` directory contains `corpus.json`, `O1.json`, `O2.json`, `O2-repeat.json`, `O2-final.json`, `Oz.json`, `external.json` and `kernels.json` through `kernels4.json`.

### W14 pipeline and byte accounting

The `-O2` preset keeps `enable_outline = false`. Neither similar-function merging nor function or sequence extraction runs. The first round retains GC inference, local subtyping and type refinement, and increases the single-use private inlining limit from 120 to 600 instructions. The general multi-site limit stays at 14. Module DCE removes dead callees before a second cleanup round. ICF can follow newly redirected calls within the remaining round limit without rerunning all analyses. Disabling convergence retains immediate caller cleanup. A two-round limit replaces the previous 1% early exit.

The GC path also tries array literals, private recursive group splitting, closed-field propagation and local struct replacement. After ICF the private inliner can consider single-site bodies up to 3,200 instructions and small shared bodies up to 12. It excludes retained functions, shares deletion credit among callers and checks total size and validation after cleanup. GC type packing is independent of outlining. Both backends compact branches and forward operands. A trailing parameterless single-result block, loop or if can now leave its result on the stack while independent arguments move below it. Any write to a moved local in the producer or condition blocks the move. Liveness decides whether the original assignment must survive.

The fixed `-O2` reports count 873,298 instructions, 5,883 defined functions and 2,723 types, down from 936,483, 7,017 and 3,241. A static count from `wasm-tools print` shows fewer direct `call` instructions on every input (115,572 → 113,181 overall). Counts of `local.get`, `local.set` and `local.tee` changed from 314,061 / 69,747 / 34,472 to 283,194 / 49,472 / 40,090. These are encoded occurrences, not dynamic execution counts. Literal conversion saved 16,013 B, closed fields 52 B, local struct replacement 569 B, private signature inlining 9,331 B, compaction 27,014 B, forwarding 50,811 B and type packing 7,137 B. Private type splitting had no separate recorded saving on these ten. These are changes at each stage and depend on earlier passes. Inlining temporarily grows Code until DCE. The GC pprof Code saving of 25,601 B versus v133 includes a shift to Data (+12,167 B). Its net saving is 13,191 B.

### W14 section deltas at -O2

Each cell is a signed byte count against v133, including section framing. Omitted sections and the eight-byte file header have zero delta. Custom combines all custom sections. First, the W13 baseline before tuning.

| Input | Type | Import | Func | Mem | Global | Export | Elem | DataCount | Code | Data | Custom | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm.wasm | +19 | 0 | +16 | 0 | 0 | 0 | 0 | -3 | +1,096 | +13 | -71 | +1,070 |
| moonbit-kernel-wasmgc.wasm | +67 | 0 | +12 | +5 | 0 | 0 | 0 | 0 | +370 | 0 | -71 | +383 |
| moonbit-self-cli-wasm.wasm | +163 | 0 | +306 | 0 | +201 | 0 | +447 | -4 | +17,722 | +372 | -71 | +19,136 |
| moonbit-self-lib-wasmgc.wasm | +1,435 | 0 | +429 | +5 | +14 | +1 | +12 | 0 | +8,629 | 0 | -71 | +10,454 |
| moon-tla-wasm.wasm | +156 | 0 | +410 | 0 | +355 | 0 | +599 | -4 | +18,938 | +773 | -73 | +21,154 |
| moon-tla-wasm-gc.wasm | +2,069 | 0 | +587 | +5 | +199 | +1 | +52 | 0 | +16,826 | 0 | -73 | +19,666 |
| moon-zk-wasm.wasm | +268 | 0 | +330 | 0 | +185 | 0 | +528 | -4 | +6,512 | +444 | -73 | +8,190 |
| moon-zk-wasm-gc.wasm | +237 | 0 | +43 | +5 | 0 | 0 | 0 | 0 | +693 | 0 | -73 | +905 |
| moon-pprof-wasm.wasm | +260 | 0 | +454 | 0 | +695 | 0 | +540 | -4 | +29,757 | +469 | -73 | +32,098 |
| moon-pprof-wasm-gc.wasm | +1,664 | 0 | +382 | +5 | +181 | +1 | +5 | 0 | +8,714 | 0 | -73 | +10,879 |
| Total | +6,338 | 0 | +2,969 | +25 | +1,830 | +3 | +2,183 | -19 | +109,257 | +2,071 | -722 | +123,935 |

The same inputs after W14. [Five external diagnostics](external-corpus.md#调参前的分段差值) were available before freezing the pipeline.

| Input | Type | Import | Func | Mem | Global | Export | Elem | DataCount | Code | Data | Custom | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| moonbit-kernel-wasm.wasm | +10 | 0 | +11 | 0 | 0 | 0 | 0 | -3 | +613 | +13 | -71 | +573 |
| moonbit-kernel-wasmgc.wasm | -6 | 0 | +2 | +5 | 0 | 0 | 0 | 0 | +259 | 0 | -71 | +189 |
| moonbit-self-cli-wasm.wasm | +140 | 0 | +198 | 0 | +201 | 0 | +447 | -4 | -4,573 | +372 | -71 | -3,290 |
| moonbit-self-lib-wasmgc.wasm | +209 | 0 | +5 | +5 | +10 | +1 | +12 | 0 | -809 | 0 | -71 | -638 |
| moon-tla-wasm.wasm | +140 | 0 | +281 | 0 | +355 | 0 | +599 | -4 | -17,685 | +773 | -73 | -15,614 |
| moon-tla-wasm-gc.wasm | +314 | 0 | +65 | +5 | +9 | +1 | +52 | 0 | -419 | 0 | -73 | -46 |
| moon-zk-wasm.wasm | +257 | 0 | +263 | 0 | +185 | 0 | +528 | -4 | -7,664 | +444 | -73 | -6,064 |
| moon-zk-wasm-gc.wasm | -30 | 0 | -3 | +5 | 0 | 0 | 0 | 0 | +291 | 0 | -73 | +190 |
| moon-pprof-wasm.wasm | +205 | 0 | +303 | 0 | +695 | 0 | +540 | -4 | -3,638 | +469 | -73 | -1,503 |
| moon-pprof-wasm-gc.wasm | +289 | 0 | +5 | +5 | +11 | +1 | +5 | 0 | -25,601 | +12,167 | -73 | -13,191 |
| Total | +1,528 | 0 | +1,130 | +25 | +1,466 | +3 | +2,183 | -19 | -59,226 | +14,238 | -722 | -39,394 |

### W14 V8 execution

[Kernel benchmark](../demo/benchmark_kernels.mjs) on Node v24.14.1, V8 13.6.233.17-node.44. Each batch calls the same instance 1,024 times cycling through 4,096–4,127. Six warm-up batches per variant precede 18 timed batches covering all six orders three times. Medians include JS calls and result stores. Compilation, instantiation and checking every result against the original are outside the timer. The linear kernel computes a weighted array sum (`sum_weighted`). The GC kernel allocates points and sums their scores (`gc_point_score`). After the first run showed substantial batch variability we ran three more Node processes. The pooled rows use all 72 timed batches per variant, including the first run.

| Target | Run | Original ms | W13 -O2 ms | W14 -O2 ms | vs original | vs W13 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| wasm | 1 | 7.987 | 8.863 | 8.324 | +4.23% | -6.08% |
| wasm | 2 | 8.102 | 8.759 | 7.864 | -2.94% | -10.22% |
| wasm | 3 | 7.958 | 8.305 | 8.673 | +8.98% | +4.43% |
| wasm | 4 | 9.033 | 8.711 | 8.954 | -0.87% | +2.79% |
| wasm | Pooled | 8.384 | 8.644 | 8.621 | +2.82% | -0.26% |
| wasmgc | 1 | 86.461 | 86.645 | 90.897 | +5.13% | +4.91% |
| wasmgc | 2 | 59.822 | 57.047 | 56.481 | -5.59% | -0.99% |
| wasmgc | 3 | 45.951 | 46.286 | 49.290 | +7.27% | +6.49% |
| wasmgc | 4 | 37.234 | 38.214 | 38.680 | +3.88% | +1.22% |
| wasmgc | Pooled | 51.917 | 52.056 | 51.283 | -1.22% | -1.49% |

All returned values matched. Against W13 the pooled medians fell 0.26% and 1.49%. Against the original, linear execution took 2.82% longer and GC took 1.22% less time. The GC result was slower than the original in three of four processes. Variation between processes is large. These two workloads cannot establish a general absence of runtime regressions.

### W14 -O1

| Input | Original B | W13 B / ms | W14 B / ms | v133 B / ms | Δ B vs v133 | Time vs v133 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `moonbit-kernel-wasm.wasm` | 10,285 | 9,733 / 33.9 | 9,733 / 31.6 | 8,509 / 37.0 | +1,224 | -14.60% |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 5,906 / 30.4 | 5,906 / 31.0 | 5,667 / 32.2 | +239 | -3.86% |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 377,903 / 195.1 | 377,903 / 203.0 | 339,214 / 260.5 | +38,689 | -22.06% |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 195,741 / 85.7 | 195,741 / 78.8 | 174,119 / 139.9 | +21,622 | -43.68% |
| `moon-tla-wasm.wasm` | 822,436 | 746,004 / 512.3 | 746,004 / 534.8 | 688,606 / 506.7 | +57,398 | +5.55% |
| `moon-tla-wasm-gc.wasm` | 353,022 | 339,300 / 239.4 | 339,300 / 253.2 | 302,058 / 286.3 | +37,242 | -11.57% |
| `moon-zk-wasm.wasm` | 536,404 | 482,948 / 307.2 | 482,948 / 275.4 | 445,573 / 326.5 | +37,375 | -15.65% |
| `moon-zk-wasm-gc.wasm` | 19,909 | 19,364 / 28.0 | 19,364 / 28.0 | 17,968 / 38.2 | +1,396 | -26.77% |
| `moon-pprof-wasm.wasm` | 639,246 | 577,873 / 329.0 | 577,873 / 315.2 | 521,731 / 347.8 | +56,142 | -9.37% |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 177,432 / 71.6 | 177,432 / 73.9 | 164,492 / 135.9 | +12,940 | -45.62% |

### W14 -O2

| Input | Original B | W13 B / ms | W14 B / ms | v133 B / ms | Δ B vs v133 | Time vs v133 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `moonbit-kernel-wasm.wasm` | 10,285 | 8,176 / 29.2 | 7,679 / 24.9 | 7,106 / 56.6 | +573 | -55.95% |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,665 / 22.2 | 4,471 / 22.9 | 4,282 / 40.2 | +189 | -42.93% |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 334,121 / 692.0 | 311,695 / 502.2 | 314,985 / 639.9 | -3,290 | -21.52% |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 164,819 / 299.1 | 153,727 / 346.9 | 154,365 / 448.9 | -638 | -22.72% |
| `moon-tla-wasm.wasm` | 822,436 | 657,639 / 1,579.5 | 620,871 / 1,365.5 | 636,485 / 1,547.4 | -15,614 | -11.76% |
| `moon-tla-wasm-gc.wasm` | 353,022 | 294,215 / 538.0 | 274,503 / 615.6 | 274,549 / 972.5 | -46 | -36.70% |
| `moon-zk-wasm.wasm` | 536,404 | 422,952 / 1,083.4 | 408,698 / 667.8 | 414,762 / 782.9 | -6,064 | -14.71% |
| `moon-zk-wasm-gc.wasm` | 19,909 | 15,997 / 47.1 | 15,282 / 46.9 | 15,092 / 118.5 | +190 | -60.46% |
| `moon-pprof-wasm.wasm` | 639,246 | 510,480 / 790.6 | 476,879 / 689.5 | 478,382 / 1,046.6 | -1,503 | -34.12% |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 160,006 / 239.2 | 135,936 / 288.9 | 149,127 / 911.1 | -13,191 | -68.29% |

### W14 -Oz

| Input | Original B | W13 B / ms | W14 B / ms | v133 B / ms | Δ B vs v133 | Time vs v133 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `moonbit-kernel-wasm.wasm` | 10,285 | 7,480 / 53.4 | 7,480 / 58.7 | 6,928 / 91.9 | +552 | -36.13% |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,388 / 37.6 | 4,388 / 39.5 | 4,180 / 56.3 | +208 | -29.86% |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 282,287 / 2,086.1 | 282,287 / 2,153.2 | 287,204 / 974.3 | -4,917 | +121.01% |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 146,752 / 859.4 | 146,752 / 915.2 | 150,256 / 646.5 | -3,504 | +41.56% |
| `moon-tla-wasm.wasm` | 822,436 | 561,561 / 3,902.6 | 561,561 / 4,005.4 | 593,526 / 2,262.5 | -31,965 | +77.03% |
| `moon-tla-wasm-gc.wasm` | 353,022 | 260,395 / 1,273.3 | 260,395 / 1,482.3 | 267,744 / 1,585.7 | -7,349 | -6.52% |
| `moon-zk-wasm.wasm` | 536,404 | 358,724 / 1,443.2 | 358,724 / 1,472.8 | 381,247 / 952.4 | -22,523 | +54.64% |
| `moon-zk-wasm-gc.wasm` | 19,909 | 14,731 / 62.2 | 14,731 / 63.4 | 14,814 / 135.5 | -83 | -53.21% |
| `moon-pprof-wasm.wasm` | 639,246 | 432,688 / 2,922.6 | 432,688 / 2,372.3 | 443,862 / 1,583.7 | -11,174 | +49.80% |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 129,150 / 647.7 | 129,150 / 611.3 | 144,477 / 1,554.7 | -15,327 | -60.68% |

## Sprint W13 same-host measurements

On 2026-12-13 the native release CLIs for `d2d0d93`, W13 and Binaryen v133 ran sequentially on Windows x64. Each preset started from the same ten SHA-256-pinned W10 inputs. After one warm-up per tool, five runs rotated the first tool in baseline, W13, v133 order. Each output hash was stable across its six invocations. Times include process startup and file I/O, excluding validation. Binaryen used `--all-features --disable-custom-descriptors --disable-compact-imports`. Each total adds the complete file sizes and per-input median wall times. Win counts compare W13 with v133 by bytes. Time deltas use unrounded medians and vary with host load.

| Preset | d2d0d93 B / ms | W13 B / ms | v133 B / ms | Δ B vs base | Time vs base | Δ B vs v133 | Smaller / larger |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -O1 | 2,932,204 / 757.4 | 2,932,204 / 762.2 | 2,667,937 / 1608.7 | +0 | +0.63% | +264,267 | 0/10 |
| -O2 | 2,573,070 / 3702.6 | 2,573,070 / 3325.9 | 2,449,135 / 5716.0 | +0 | -10.18% | +123,935 | 0/10 |
| -Oz | 2,247,730 / 7874.4 | 2,198,156 / 8500.3 | 2,294,238 / 8134.3 | -49,574 | +7.95% | -96,082 | 8/2 |

All ten `-Oz` outputs shrank versus the baseline. Both lower presets produced byte-identical files to the baseline. W13 and the baseline each matched 30/30 runtime comparisons, Binaryen matched 24/30. Both kernel modules showed the known export identity change under all three Binaryen presets. All 90 outputs passed the MoonBit, V8 and wasm-tools 1.264.0 validators. Correctness checks ran separately from timing. The ignored `demo/out/w13/` directory holds `O1.json`, `O2.json`, `Oz.json` and `corpus-gate.json`.

Linear pprof accounted for 401.9 ms of the 625.8 ms increase in the five-run `-Oz` sum. A separate follow-up used one warm-up and eight measurements per variant, rotating four builds and reversing the order for the last four rounds. Wall-time medians were 1,886.3 ms (baseline), 1,868.7 ms (escape change), 1,781.7 ms (forwarding added) and 1,993.1 ms (both optimizations). W13 took 5.66% longer than the baseline in this follow-up and was slower than forwarding alone in all eight rounds. The shared inlining change saved 262 B on this input and 1,517 B on the ten combined. In the earlier three-run ablation without a separate warm-up, summed medians were 7.037, 7.599 and 7.212 s for escape only, forwarding added and both changes. The aggregate timing did not show the same penalty for adding inlining as the isolated pprof run. Wall times overlap across runs. We retained both changes for the combined corpus size savings, with a measurable cost on linear pprof. These samples do not establish a stable speedup. The main table retains the original five rotations. Summing the two independently timed sets (ten fixed inputs with five rotations and six external inputs with three), W13 saves 98,922 B and adds 123.2 ms (+0.70%) to the sum of medians relative to `d2d0d93`. Against v133, the same 16 outputs save 123,375 B and add 71.7 ms (+0.40%). The lower measured time on mooncalc offsets much of the pprof regression.

### W13 byte accounting

The escape fix separates function, aggregate and external references while following concrete dependencies. It changed no final bytes on the ten fixed `-Oz` inputs or the three GC diagnostics. On moon-cel GC, MoonLean and mooncalc, function signatures explained 2,069, 1,594 and 1,515 B of the 2,266, 1,773 and 1,619 B Type gaps. The final Type gaps are 2,175, 1,673 and 1,522 B. On linear moon-cel the largest excesses were `local.get` (+20,095 B), `local.set` (+9,580 B) and `local.tee` (+7,754 B). Other instructions and framing partly offset them. The Code gap fell from 35,419 to 18,848 B.

In separate `-Oz` builds the fixed corpus went from 2,247,730 B after the escape fix to 2,199,673 B with operand forwarding and 2,198,156 B with shared private inlining credit. The two savings include downstream effects. The inliner preserves public signatures and requires a valid, smaller module after cleanup. On the six external inputs W13 saved 49,348 B versus baseline at `-Oz` with a -5.14% change in summed median time. The previously measured moonflac was held out of W13 tuning. [External measurements and instruction ledger](external-corpus.md)

### W13 -O1

| Input | Original B | d2d0d93 B / ms | W13 B / ms | v133 B / ms | Δ B vs v133 | Δ ms vs base |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `moonbit-kernel-wasm.wasm` | 10,285 | 9,733 / 13.3 | 9,733 / 13.8 | 8,509 / 20.1 | +1,224 | +0.4 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 5,906 / 12.7 | 5,906 / 12.3 | 5,667 / 17.5 | +239 | -0.3 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 377,903 / 99.1 | 377,903 / 100.9 | 339,214 / 199.5 | +38,689 | +1.8 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 195,741 / 52.9 | 195,741 / 52.8 | 174,119 / 106.7 | +21,622 | -0.1 |
| `moon-tla-wasm.wasm` | 822,436 | 746,004 / 188.5 | 746,004 / 182.5 | 688,606 / 434.3 | +57,398 | -6.0 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 339,300 / 86.0 | 339,300 / 90.0 | 302,058 / 176.5 | +37,242 | +4.0 |
| `moon-zk-wasm.wasm` | 536,404 | 482,948 / 104.9 | 482,948 / 111.3 | 445,573 / 248.5 | +37,375 | +6.4 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 19,364 / 15.3 | 19,364 / 15.7 | 17,968 / 25.4 | +1,396 | +0.4 |
| `moon-pprof-wasm.wasm` | 639,246 | 577,873 / 135.7 | 577,873 / 135.4 | 521,731 / 271.6 | +56,142 | -0.3 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 177,432 / 49.0 | 177,432 / 47.5 | 164,492 / 108.5 | +12,940 | -1.4 |

### W13 -O2

| Input | Original B | d2d0d93 B / ms | W13 B / ms | v133 B / ms | Δ B vs v133 | Δ ms vs base |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `moonbit-kernel-wasm.wasm` | 10,285 | 8,176 / 24.7 | 8,176 / 24.9 | 7,106 / 50.4 | +1,070 | +0.1 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,665 / 16.7 | 4,665 / 16.6 | 4,282 / 36.2 | +383 | -0.0 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 334,121 / 412.1 | 334,121 / 400.8 | 314,985 / 536.1 | +19,136 | -11.3 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 164,819 / 238.7 | 164,819 / 236.8 | 154,365 / 405.6 | +10,454 | -1.8 |
| `moon-tla-wasm.wasm` | 822,436 | 657,639 / 888.9 | 657,639 / 809.6 | 636,485 / 1218.2 | +21,154 | -79.3 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 294,215 / 428.6 | 294,215 / 423.9 | 274,549 / 854.5 | +19,666 | -4.7 |
| `moon-zk-wasm.wasm` | 536,404 | 422,952 / 930.4 | 422,952 / 626.3 | 414,762 / 734.9 | +8,190 | -304.1 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 15,997 / 37.0 | 15,997 / 33.7 | 15,092 / 99.5 | +905 | -3.4 |
| `moon-pprof-wasm.wasm` | 639,246 | 510,480 / 524.2 | 510,480 / 543.3 | 478,382 / 953.9 | +32,098 | +19.2 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 160,006 / 201.5 | 160,006 / 209.9 | 149,127 / 826.7 | +10,879 | +8.4 |

### W13 -Oz

| Input | Original B | d2d0d93 B / ms | W13 B / ms | v133 B / ms | Δ B vs v133 | Δ ms vs base |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `moonbit-kernel-wasm.wasm` | 10,285 | 7,789 / 38.1 | 7,480 / 29.9 | 6,928 / 58.0 | +552 | -8.2 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,403 / 25.9 | 4,388 / 23.1 | 4,180 / 41.5 | +208 | -2.8 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 289,638 / 850.7 | 282,287 / 877.3 | 287,204 / 692.5 | -4,917 | +26.7 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 148,298 / 514.5 | 146,752 / 533.4 | 150,256 / 512.0 | -3,504 | +18.9 |
| `moon-tla-wasm.wasm` | 822,436 | 576,476 / 2251.6 | 561,561 / 2336.2 | 593,526 / 1841.9 | -31,965 | +84.6 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 263,099 / 1063.7 | 260,395 / 1116.9 | 267,744 / 1385.0 | -7,349 | +53.2 |
| `moon-zk-wasm.wasm` | 536,404 | 366,788 / 1316.8 | 358,724 / 1333.4 | 381,247 / 915.8 | -22,523 | +16.6 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 14,872 / 73.7 | 14,731 / 66.9 | 14,814 / 136.7 | -83 | -6.7 |
| `moon-pprof-wasm.wasm` | 639,246 | 446,236 / 1243.0 | 432,688 / 1644.8 | 443,862 / 1154.1 | -11,174 | +401.9 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 130,131 / 496.5 | 129,150 / 538.4 | 144,477 / 1397.0 | -15,327 | +41.8 |

## Sprint W12 same-host measurements

On 2026-12-13 the native release CLIs for `dd710bc`, W12 and Binaryen v133 ran sequentially on Windows x64 with one warm-up and five rotations per SHA-256-pinned W10 input. The table gives full file bytes and median CLI wall time for `-Oz`. Binaryen flags were `--all-features --disable-custom-descriptors --disable-compact-imports`.

| Fixture | Input B | dd710bc B / ms | W12 B / ms | v133 B / ms |
|---|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` | 10,285 | 7,967 / 30.19 | 7,789 / 32.76 | 6,928 / 61.37 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,403 / 25.24 | 4,403 / 24.40 | 4,180 / 41.61 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 294,459 / 893.30 | 289,638 / 977.57 | 287,204 / 740.58 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 148,298 / 537.47 | 148,298 / 558.14 | 150,256 / 536.75 |
| `moon-tla-wasm.wasm` | 822,436 | 584,537 / 1822.10 | 576,476 / 1955.76 | 593,526 / 1795.21 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 263,133 / 895.78 | 263,099 / 902.30 | 267,744 / 1300.69 |
| `moon-zk-wasm.wasm` | 536,404 | 374,116 / 918.90 | 366,788 / 970.90 | 381,247 / 822.74 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 14,873 / 56.57 | 14,872 / 54.19 | 14,814 / 126.46 |
| `moon-pprof-wasm.wasm` | 639,246 | 453,945 / 1117.20 | 446,236 / 1157.82 | 443,862 / 1094.29 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 130,212 / 429.23 | 130,131 / 431.95 | 144,477 / 1214.34 |

W12 saved 28,213 B overall. Linear inputs accounted for 28,097 B. The signed-index ordering saved 81 B on GC pprof, 34 B on GC TLA and 1 B on GC zk. The GC kernel and self library retained their sizes. Summed medians were 6.726 s, 7.066 s (+5.05% against baseline) and 7.734 s respectively. These are end-to-end measurements. The W10 pass timings and ledgers below describe earlier builds.

The sum across the ten files hides differences between presets and projects. W12 beats v133 on 5 of ten `-Oz` outputs. Both lower presets retain the baseline sizes.

| Preset | dd710bc B | W12 B | v133 B | W12 minus v133 B |
|---|---:|---:|---:|---:|
| -O1 | 2,932,204 | 2,932,204 | 2,667,937 | +264,267 |
| -O2 | 2,573,070 | 2,573,070 | 2,449,135 | +123,935 |
| -Oz | 2,275,943 | 2,247,730 | 2,294,238 | −46,508 |

All 90 outputs for `-O1`, `-O2` and `-Oz` passed the built-in validator, V8 and wasm-tools 1.264.0. W12 and baseline each matched 30/30 runtime probes. Binaryen matched 24/30, with the same six kernel export-identity differences. Local reports are `demo/out/w12/corpus.json` and `demo/out/w12/rotation.json`.

A void call at the end of a value-producing arm may leave a result below its argument. Hoisting that call used to invalidate the rewritten arm and roll back unrelated compacted functions at module validation. Common tails now require matching result arity and type. Linear memory operations have bounded stack effects for forwarding, but remain barriers to speculative execution. [External results and controlled experiments](external-corpus.md) cover five other authors, including a held-out FLAC decoder.

## Sprint W10 same-host measurements

The Windows x64 run used MoonBit CLI 0.1.20261126, Node.js 24.14.1 and wasm-tools 1.264.0. W9 (`c260f4d`), W10 and Binaryen v133 processed the same ten SHA-256-checked inputs, including six pinned sibling artifacts. Binaryen used `--all-features --disable-custom-descriptors --disable-compact-imports`. After verification, the native CLIs ran sequentially with one warm-up per input in W9, W10, v133 order. Five measured runs rotated the first optimizer by one position each time. Each cell gives output bytes and median wall time for `-Oz`.

| Fixture | Input B | W9 B / ms | W10 B / ms | Binaryen v133 B / ms |
|---|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` | 10,285 | 7,967 / 33.19 | 7,967 / 29.67 | 6,928 / 61.58 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,462 / 25.03 | 4,403 / 25.12 | 4,180 / 43.85 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 294,459 / 1130.98 | 294,459 / 1021.42 | 287,204 / 810.90 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 149,692 / 716.79 | 148,298 / 632.60 | 150,256 / 581.41 |
| `moon-tla-wasm.wasm` | 822,436 | 584,537 / 2460.80 | 584,537 / 2192.91 | 593,526 / 1987.81 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 266,937 / 1219.78 | 263,133 / 1072.16 | 267,744 / 1466.89 |
| `moon-zk-wasm.wasm` | 536,404 | 374,116 / 1170.50 | 374,116 / 1129.97 | 381,247 / 896.91 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 15,060 / 63.15 | 14,873 / 59.23 | 14,814 / 130.41 |
| `moon-pprof-wasm.wasm` | 639,246 | 453,945 / 1637.37 | 453,945 / 1532.84 | 443,862 / 1252.93 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 147,901 / 551.26 | 130,212 / 471.66 | 144,477 / 1320.63 |

The summed medians were **8.168 s** for W10, 9.009 s for W9 and 8.553 s for v133. W10 was 9.34% below same-batch W9 and 4.51% below v133. The historical W9 sum was 7.151 s. Five GC outputs shrank by 23,133 B combined and all five linear outputs retained their W9 size. The three large GC fixtures and linear TLA and zk beat v133. The two kernels, linear self CLI, linear pprof and GC zk remain larger.

All 90 outputs across three presets and three optimizers passed MoonBit, V8 and wasm-tools validation. W10 matched the original on 30/30 runtime comparisons. Binaryen reproduced its six kernel export-identity differences. The correctness run and separate rotating timings are recorded locally in `demo/out/corpus/results.json` and `demo/out/corpus/w10-rotating-order.json`.

### W10 pass timings

The instrumented native builds used monotonic timers, one warm-up and five alternating measurements. Each cell gives **W9 → W10 ms / W10 bytes saved**. Timings sum all rounds of a pass per run before taking the median. Savings are signed differences between consecutive encoded module sizes, including any change to LEB prefixes. A zero can include unsuccessful attempts. A dash indicates no timer for that build.

| Pass | Self library WasmGC | TLA WasmGC | pprof WasmGC |
|---|---:|---:|---:|
| `strip-custom` | 0.58 → 0.57 / 4,546 | 1.10 → 1.38 / 6,108 | 0.52 → 0.51 / 2,526 |
| `wasmgc-array-literals` | — → 1.11 / 0 | — → 2.10 / 0 | — → 9.25 / 16,013 |
| `wasmgc-struct-inference` | 6.17 → 6.40 / 0 | 8.56 → 7.64 / 0 | 3.91 → 3.69 / 0 |
| `wasmgc-gufa` | 5.77 → 6.00 / 0 | 7.42 → 7.05 / 0 | 3.69 → 3.56 / 0 |
| `dedup-types` | 13.45 → 13.25 / 5,690 | 22.32 → 22.54 / 7,562 | 9.73 → 9.24 / 2,459 |
| `wasmgc-type-refine` | 28.22 → 27.79 / 0 | 35.44 → 37.35 / 0 | 14.12 → 14.35 / 0 |
| `wasmgc-local-subtyping` | 2.70 → 2.67 / 0 | 6.44 → 6.87 / 6 | 1.71 → 1.72 / 0 |
| `const-globals` | 1.99 → 1.87 / 0 | 3.98 → 4.01 / 1 | 1.65 → 1.61 / 0 |
| `write-only-globals` | 1.48 → 1.45 / 0 | 2.08 → 1.87 / 0 | 0.78 → 0.77 / 0 |
| `dae` | 30.54 → 30.90 / -162 | 49.41 → 52.34 / -478 | 18.33 → 18.40 / -549 |
| `simd-opt` | 9.01 → 9.23 / 0 | 15.81 → 17.32 / 0 | 7.73 → 7.56 / 0 |
| `const-fold+peephole` | 21.52 → 22.77 / 3,096 | 41.48 → 42.04 / 4,168 | 18.53 → 18.24 / 3,129 |
| `wasmgc-opt` | 15.94 → 16.26 / 1 | 31.13 → 31.57 / 1 | 12.40 → 11.44 / 3 |
| `local-cse` | 23.74 → 17.21 / 38 | 41.32 → 31.16 / 81 | 18.76 → 13.08 / 46 |
| `cse-v2` | 44.32 → 35.64 / 422 | 78.85 → 61.73 / 634 | 40.69 → 30.20 / 303 |
| `code-folding` | 13.17 → 13.25 / 525 | 27.36 → 26.65 / 1,058 | 10.56 → 10.33 / 75 |
| `simplify-cfg` | 8.81 → 8.63 / 494 | 16.82 → 17.41 / 1,127 | 7.92 → 7.66 / 1,031 |
| `cfg-merge` | 8.91 → 9.06 / 385 | 16.80 → 18.05 / 570 | 7.90 → 7.71 / 429 |
| `dce-instr` | 9.34 → 9.23 / 37 | 20.13 → 17.32 / 137 | 7.88 → 7.39 / 326 |
| `local-dse` | 49.04 → 47.88 / 3,466 | 93.59 → 91.89 / 5,683 | 39.18 → 36.58 / 1,968 |
| `coalesce-locals` | 32.90 → 33.90 / 8,858 | 61.34 → 60.73 / 13,166 | 27.36 → 27.74 / 2,622 |
| `local-opt` | 34.37 → 15.30 / 1,463 | 75.50 → 33.23 / 3,722 | 27.94 → 10.89 / 1,301 |
| `module-dce` | 27.88 → 27.79 / 47,912 | 51.92 → 50.43 / 68,165 | 26.05 → 25.32 / 47,635 |
| `merge-funcs (ICF)` | 12.86 → 12.91 / 5,636 | 21.13 → 21.30 / 7,110 | 8.89 → 8.76 / 1,608 |
| `inline` | 34.46 → 33.09 / -40,314 | 34.64 → 35.27 / -57,791 | 22.28 → 19.85 / -40,815 |
| `opt-data` | 0.00 → 0.00 / 0 | 0.00 → 0.00 / 0 | 0.00 → 0.00 / 0 |
| `wasmgc-private-types` | 1.90 → 1.87 / 0 | 4.25 → 3.98 / 0 | 1.92 → 1.90 / 0 |
| `wasmgc-closed-fields` | 1.22 → 1.22 / 0 | 2.92 → 2.74 / 0 | 11.59 → 10.79 / 23 |
| `wasmgc-local-struct-sra` | 18.76 → 18.12 / 143 | 37.99 → 33.29 / 239 | 13.59 → 12.03 / 177 |
| `wasmgc-inline-signatures` | 30.25 → 28.29 / 1,883 | 65.93 → 56.30 / 2,138 | 29.30 → 26.41 / 1,597 |
| `merge-similar` | 5.16 → 5.11 / 310 | 13.07 → 9.47 / 2,112 | 5.46 → 5.30 / 956 |
| `merge-similar-calls` | 3.75 → 3.63 / 209 | 10.97 → 9.41 / 283 | 5.36 → 5.15 / 198 |
| `outline` | 0.22 → 0.21 / 0 | 5.89 → 5.06 / 18 | 2.55 → 2.43 / 78 |
| `outline-sequences` | 71.57 → 29.42 / 7,307 | 175.35 → 63.48 / 13,160 | 73.04 → 25.66 / 5,557 |
| `wasmgc-inline-after-outline` | 27.40 → 29.22 / 596 | 49.79 → 50.87 / 953 | 24.11 → 27.62 / 702 |
| `wasmgc-compact` | — → 14.16 / 1,370 | — → 31.03 / 3,356 | — → 11.66 / 1,564 |
| `pack-func-indices` | 2.22 → 2.24 / 1,525 | 3.86 → 4.35 / 2,982 | 1.81 → 1.70 / 975 |
| `pack-type-indices` | 3.89 → 3.74 / 993 | 7.48 → 8.67 / 3,618 | 3.34 → 3.07 / 1,491 |

The separate linear TLA profile showed a regression in `outline-sequences` from 87.03 to 103.49 ms. Its whole CLI still improved in both the instrumented and rotating runs. The GC results include timing probes inside the width loops, so comparisons with historical W7 runs are approximate.

For each window width the next table gives **W9 → W10 ms / accepted helper savings in bytes**. Width time includes indexing and candidate work. Shared tokenization, sorting, module rewriting, final validation and accounting are charged only to the pass. Savings subtract captured arguments, calls, helper bodies, Function entries and any new signatures. Caller and section length changes appear only in the exact pass totals above. The byte credits reflect the greedy scan order. Removing one width can change which overlapping sites are claimed.

| Width | Self library WasmGC | TLA WasmGC | pprof WasmGC |
|---:|---:|---:|---:|
| 5 | 16.01 → 2.61 / 961 | 42.09 → 7.55 / 3,999 | 18.06 → 2.88 / 2,292 |
| 6 | 10.38 → 1.78 / 132 | 27.47 → 3.28 / 431 | 13.00 → 1.58 / 138 |
| 7 | 8.47 → 1.48 / 73 | 20.12 → 2.83 / 662 | 9.96 → 1.28 / 160 |
| 8 | 11.91 → 3.82 / 2,158 | 32.25 → 9.13 / 4,628 | 12.35 → 3.05 / 1,403 |
| 12 | 3.33 → 1.29 / 247 | 9.00 → 3.75 / 376 | 3.32 → 1.33 / 544 |
| 16 | 1.60 → 1.02 / 1,394 | 3.32 → 2.57 / 443 | 1.12 → 0.73 / 45 |
| 24 | 0.23 → 0.19 / 13 | 0.23 → 0.19 / 0 | 0.18 → 0.14 / 0 |
| 32 | 0.16 → 0.16 / 2,258 | 0.21 → 0.22 / 2,421 | 0.42 → 0.43 / 904 |
| 48 | 1.19 → 1.13 / 66 | 2.00 → 1.69 / 176 | 0.63 → 0.61 / 61 |

All widths contributed on at least one large GC input. Width 24 saved 13 B on the self library and cost little on the other two. W10 keeps the scan order. For buckets of at most six occurrences it first computes an optimistic saving across all free sites, charging each distinct capture once per site. If even that cannot pay for the cheapest helper, it skips stack inference and serialization. A second lower bound avoids type lookup when the body already costs too much. Surviving candidates still need exact typed rebinding or validation. All three pass savings match W9. Raw samples are in `demo/out/w10-pass-profile.json`.

### W10 WasmGC size accounting

Section sizes include headers. The three values in each cell are W9 → W10 / Binaryen v133. The final column counts private definitions called directly once. The opcode ledger uses disassembly offsets and reconciles each complete Code payload, including locals, body prefixes and the function count.

| Fixture | Type B | Function B | Code B | Data B | Private single-use |
|---|---:|---:|---:|---:|---:|
| Self library | 5,269 → 5,244 / 4,207 | 826 → 818 / 627 | 130,427 → 129,066 / 132,251 | 12,013 → 12,013 / 12,013 | 7 → 3 / 0 |
| TLA | 11,538 → 11,511 / 9,753 | 1,694 → 1,688 / 1,197 | 232,885 → 229,114 / 235,997 | 18,265 → 18,265 / 18,265 | 43 → 40 / 0 |
| pprof | 5,506 → 5,462 / 4,458 | 830 → 824 / 634 | 130,082 → 100,276 / 127,898 | 10,003 → 22,170 / 10,003 | 15 → 12 / 0 |

On pprof, Code shrank by 29,806 B, Type by 44 B and Function by 6 B. Data grew by 12,167 B. The net saving is 17,689 B. The early array pass alone saved 16,013 B before convergence. It replaced the initialization of a 1,392-element i64 array and a 256-element i32 array. The two new passive payloads matched all 11,136 and 1,024 little-endian bytes reconstructed from the input constants. Existing data indices and bytes stayed intact.

The matcher requires a fresh numeric array, an initial literal, a constant length and exactly the consecutive in-bounds writes from index 1 through the last element on the same local. Each new execution still allocates a fresh array. Dynamic values, gaps, duplicated indices, early escapes and intervening effects stop this rewrite. A separate V8 check compared 192 reads across i8, i16, i32, i64, f32 and f64 arrays, including signed zero and NaN payloads via integer reinterpretation.

| pprof encoded bytes | W9 | W10 | v133 | W10 − v133 |
|---|---:|---:|---:|---:|
| `local.get` | 27,576 | 23,911 | 25,592 | -1,681 |
| `local.set` | 5,068 | 4,736 | 4,168 | +568 |
| `local.tee` | 2,702 | 3,018 | 3,504 | -486 |
| Local declarations | 3,584 | 3,562 | 2,660 | +902 |
| `if` | 5,655 | 4,918 | 4,070 | +848 |
| `else` | 1,537 | 1,104 | 1,171 | -67 |
| `end` | 3,553 | 3,238 | 3,082 | +156 |
| `br_if` | 260 | 360 | 642 | -282 |
| `select` | 12 | 283 | 258 | +25 |
| `call` | 5,725 | 5,712 | 5,234 | +478 |
| `i64.const` | 15,705 | 1,272 | 15,672 | -14,400 |
| `array.set` | 5,382 | 444 | 5,441 | -4,997 |

The earlier +2,092 B for `local.get` and +1,068 B for declarations are W8 deltas. The W9 deltas were +1,984 B and +924 B. W10 has 2,061 non-parameter locals across 426 bodies, against 1,440 across 321 for v133. No W10 function has separate groups for the same encoded local type. Non-null reference groups account for 2,215 B against 1,533 B, or 682 B of the 902 B declaration gap. Each function also pays a vector count. Merging more slots within an existing group often leaves its count in the same LEB width. The larger opportunities involve removing whole typed groups, calls and signatures. Raw ledgers are in `demo/out/w10-sections.json`.

### W10 late cleanup and remaining limits

The after-outline trace counts distinct private single-use candidates at that stage. Each column shows W9 → W10. The callee cap rose from 1,600 to 3,200 instructions, the caller growth cap from 4,096 to 8,192 and temporary cleanup credit from 36 to 48 bytes. The inliner checks the actual encoded module after cleanup and DCE and validates the result.

| Fixture | Candidates | Inlined | Cost rejected | Recursive component | Callee cap |
|---|---:|---:|---:|---:|---:|
| Self library | 33 | 26 → 30 | 6 → 3 | 0 → 0 | 1 → 0 |
| TLA | 74 | 31 → 34 | 12 → 11 | 29 → 29 | 2 → 0 |
| pprof | 42 | 27 → 30 | 12 → 10 | 2 → 2 | 1 → 0 |

The remaining private single-use candidates failed the encoded cost check or belonged to a recursive component. Expanding the budget further cannot clear the 29 recursive TLA cases. The pprof Type and Function sections still exceed v133 by 1,004 B and 190 B. The aggregate `call` delta includes calls to shared helpers and changes in index width.

Copy facts enter single-entry blocks and conditional arms in late inlined callers. Loops, exception regions and joins start with empty facts. Slot reuse requires identical types and noninterfering live ranges, including catch targets. Scalar replacement follows single-write copies only when every read is dominated and ends in a field access or another covered copy. Mutable and packed fields, escaping identity and conditional initialization across joins remain excluded.

The final compactor looks ahead up to 32 instructions. It keeps the original producer in place, rejects an intervening stack underflow or target write and retains a tee when another read needs the slot. It can lift a shared stack-neutral prefix past a stable local condition, factor a common store, field read or unary call, and remove a result-bearing conditional around an unconditional exit. It adjusts nested branch and catch depths. Combining nested guards with `i32.and` requires normalized booleans and a safe inner condition. Select conversion requires three complete, nontrapping, reorderable expressions. It rejects loads, calls, writes, integer division and trapping conversions. Only smaller encoded bodies survive, followed by whole-module validation.

## Sprint W9 same-host measurements

W8 (`8097bb6`), W9 and Binaryen v133 processed ten identical inputs on Windows x64 with Node.js 24.14.1 and wasm-tools 1.264.0. All ten SHA-256 hashes match the W8 manifest. The six sibling binaries are pinned release artifacts. Each pair of bytes and milliseconds uses one warm-up and five measured native CLI runs, with optimizer order rotated on every repetition. The validation scripts ran in parallel. Benchmark processes ran sequentially after those scripts exited, with ordinary Windows desktop processes still active. Raw timings are in `demo/out/corpus/w9-rotating-order.json`. Validation results and tool versions are in `demo/out/corpus/results.json`.

| Fixture | Input B | W8 B / ms | W9 B / ms | Binaryen v133 B / ms |
|---|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` | 10,285 | 7,967 / 29.43 | 7,967 / 29.12 | 6,928 / 55.19 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,504 / 21.68 | 4,462 / 22.74 | 4,180 / 40.84 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 294,459 / 863.76 | 294,459 / 841.90 | 287,204 / 706.24 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 150,240 / 602.68 | 149,692 / 630.87 | 150,256 / 568.63 |
| `moon-tla-wasm.wasm` | 822,436 | 584,537 / 1908.76 | 584,537 / 1919.57 | 593,526 / 1754.42 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 267,574 / 997.92 | 266,937 / 991.08 | 267,744 / 1295.01 |
| `moon-zk-wasm.wasm` | 536,404 | 374,116 / 1017.60 | 374,116 / 1002.86 | 381,247 / 839.37 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 15,133 / 55.12 | 15,060 / 56.65 | 14,814 / 124.44 |
| `moon-pprof-wasm.wasm` | 639,246 | 453,945 / 1217.92 | 453,945 / 1186.26 | 443,862 / 1123.08 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 148,602 / 449.96 | 147,901 / 469.97 | 144,477 / 1158.99 |

W9 saves 2,001 B across the corpus. Five outputs shrink and five preserve their W8 size. The sum of the per-fixture medians is 7.151 s for W9, 7.165 s for W8 and 7.666 s for v133. W9 is 0.19% lower than the same-batch W8 result. The historical W8 rotating-order result was 12.645 s. All 90 outputs passed MoonBit, V8 and wasm-tools validation, and W9 passed all 30 runtime comparisons. Binaryen reproduced its six kernel export-identity differences.

### W9 pass timings

The instrumented native builds use the same monotonic timer around each pass and its byte accounting. Each cell sums all rounds before taking the median of five rotated-order runs after one warm-up. These samples are in `demo/out/w9-pass-profile.json`.

| Fixture | Pass | W7 ms | W8 ms | W9 ms |
|---|---|---:|---:|---:|
| Self library WasmGC | `merge-funcs (ICF)` | 35.51 | 38.21 | 11.32 |
| Self library WasmGC | `outline-sequences` | 44.92 | 59.99 | 57.90 |
| Self library WasmGC | `wasmgc-private-types` | — | 1.69 | 1.70 |
| Self library WasmGC | `wasmgc-local-struct-sra` | — | — | 16.12 |
| Self library WasmGC | `wasmgc-inline-signatures` | — | 26.79 | 27.08 |
| Self library WasmGC | `wasmgc-inline-after-outline` | — | — | 23.56 |
| TLA Linear | `merge-funcs (ICF)` | 117.73 | 110.24 | 56.25 |
| TLA Linear | `outline-sequences` | 68.70 | 74.56 | 66.75 |
| TLA WasmGC | `merge-funcs (ICF)` | 66.24 | 65.57 | 17.84 |
| TLA WasmGC | `outline-sequences` | 105.25 | 148.18 | 145.02 |
| TLA WasmGC | `wasmgc-private-types` | — | 3.46 | 3.53 |
| TLA WasmGC | `wasmgc-local-struct-sra` | — | — | 29.57 |
| TLA WasmGC | `wasmgc-inline-signatures` | — | 46.97 | 48.55 |
| TLA WasmGC | `wasmgc-inline-after-outline` | — | — | 38.49 |
| pprof WasmGC | `merge-funcs (ICF)` | 31.44 | 29.43 | 7.96 |
| pprof WasmGC | `outline-sequences` | 49.88 | 66.57 | 65.70 |
| pprof WasmGC | `wasmgc-private-types` | — | 1.71 | 1.71 |
| pprof WasmGC | `wasmgc-local-struct-sra` | — | — | 11.11 |
| pprof WasmGC | `wasmgc-inline-signatures` | — | 24.31 | 23.96 |
| pprof WasmGC | `wasmgc-inline-after-outline` | — | — | 22.89 |

ICF filters singleton shapes, buckets by function type, encoded body length and 64-bit FNV-1a, and resolves collisions with exact canonical bytes. Unchanged function bodies can reuse the encoding across sweeps. The late convergence loop resweeps only when a surviving function referenced a redirected definition. Outlining hashes windows from a shared polynomial prefix, enumerates longer windows only at repeated short starts, and reuses cached body lengths for the exact size check. ICF is below W7 on all four profiled inputs. GC outlining still takes more time than W7, and the two new GC passes add 33–68 ms on the larger GC probes.

### W9 WasmGC size accounting

| Fixture | Type B W8 → W9 / v133 | Function B W8 → W9 / v133 | Code B W8 → W9 / v133 | Total W9 − v133 B | Private single-use W8 → W9 |
|---|---:|---:|---:|---:|---:|
| Self library WasmGC | 5,462 → 5,269 / 4,207 | 878 → 826 / 627 | 130,730 → 130,427 / 132,251 | -564 | 33 → 7 |
| TLA WasmGC | 11,729 → 11,538 / 9,753 | 1,756 → 1,694 / 1,197 | 233,268 → 232,885 / 235,997 | -807 | 74 → 43 |
| pprof WasmGC | 5,660 → 5,506 / 4,458 | 884 → 830 / 634 | 130,575 → 130,082 / 127,898 | +3,424 | 42 → 15 |

The W8 late inliner trace recorded 157 single-use candidates on the self library, 231 on TLA and 155 on pprof. Encoded binding costs rejected 19, 30 and 23 respectively. The 600-instruction callee limit excluded 10, 13 and 11. The recursion or caller-growth gate rejected 0, 31 and 2. The wrapped multivalue gate recorded zero rejections. Counts are distinct definition indices at the pre-outline inlining stage. Final single-use counts above come from scanning the optimized binaries, where layout can introduce new helpers. Binaryen v133 has zero in that final category on these fixtures.

On pprof, the W8 Code gap of 2,677 B decomposes into positive deltas including `local.get` (+2,092 B), `if` (+1,585 B), local declarations (+1,068 B), `local.set` (+866 B) and `call` (+584 B). Other opcodes offset these deltas. The attribution counts encoded bytes between disassembly offsets and accounts for all Code payload bytes. It measures aggregate opcode differences across independently laid-out modules. The raw section and opcode counts are in `demo/out/w9-sections.json`.

The after-outline inliner raises the single-use callee cap to 1,600 instructions and permits up to 36 bytes of temporary cleanup credit. It forwards leading parameters for callees with locals and coalesces affected locals before final exact size and semantic validation. Running that budget before outlining saved bytes in the inliner but increased final TLA and pprof sizes in the tuning run. Kept after outlining, it saves 566 B on the self library, 469 B on TLA and 575 B on pprof before index packing.

Private-type collisions now retain the affected original recursive groups and their dependencies, allowing independent groups to split. The local allocation pass requires the struct local's only write to dominate all adjacent field reads in their structured region. It retains producers and consumes their results in reverse stack order. It also replaces zero-filled arrays with `array.new_default` when the length comes from a single pure push. The combined pass saves 143, 239 and 179 B before outlining and packing. Aliased values, conditional initialization before a join, mutable or packed struct fields, and cross-function escape analysis remain open. The Type and Function gaps still contribute to the pprof difference.

## Sprint W8 same-host measurements

W7 and W8 were measured again on Windows x64 with Node.js 24.14.1, wasm-tools 1.264.0 and the same Binaryen v133 flags. The six sibling build artifacts came from the pinned W7 corpus because the current sibling checkouts have moved. All ten input SHA-256 hashes match the W7 manifest. Each timing is the median of five native CLI runs after one warm-up. The raw timings and hashes are in `demo/out/corpus/results.json`.

| Fixture | Input B | W7 B / ms | W8 B / ms | Binaryen v133 B / ms |
|---|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` | 10,285 | 7,967 / 39.69 | 7,967 / 34.29 | 6,928 / 65.83 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,574 / 27.76 | 4,504 / 28.81 | 4,180 / 49.01 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 294,459 / 1536.33 | 294,459 / 1642.47 | 287,204 / 865.53 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 152,151 / 930.13 | 150,240 / 1206.47 | 150,256 / 644.42 |
| `moon-tla-wasm.wasm` | 822,436 | 584,537 / 3866.12 | 584,537 / 3248.54 | 593,526 / 2813.55 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 269,417 / 2628.11 | 267,574 / 2621.56 | 267,744 / 2000.64 |
| `moon-zk-wasm.wasm` | 536,404 | 374,116 / 3060.92 | 374,116 / 2007.16 | 381,247 / 1436.07 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 15,465 / 70.62 | 15,133 / 75.83 | 14,814 / 194.68 |
| `moon-pprof-wasm.wasm` | 639,246 | 453,945 / 2124.67 | 453,945 / 2167.94 | 443,862 / 1778.84 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 150,531 / 1257.93 | 148,602 / 576.73 | 144,477 / 2587.07 |

The summed medians are 13.610 s for W8, 15.542 s for the same-batch W7 rerun and 12.436 s for v133. The historical W7 measurement was 13.411 s. The self library recorded 1206.47 ms, with a +29.71% change from the same-batch W7 sample and a +42.82% change from the historical W6 result. W8 saved 6,085 B across the corpus. All 90 outputs passed MoonBit, V8 and wasm-tools validation, and W8 matched the input in all 30 runtime comparisons. The comparison recorded 6 Binaryen export-identity mismatches on the two kernel fixtures.

The separate timing run rotated optimizer order on each repetition to reduce the effect of clock-speed and host-load drift. Its summed medians were 13.988 s for W7, 12.645 s for W8 and 11.503 s for v133. Raw samples are in `demo/out/corpus/w8-rotating-order.json`.

| Rotating-order fixture | W7 | W8 | v133 |
|---|---:|---:|---:|
| Self library WasmGC | 812.11 ms | 741.61 ms | 671.86 ms |

## Sprint W8 size accounting

The Type section gap was primarily a function signature gap. The following counts come from the W7 and v133 binaries at `-Oz`. Function, struct and array entries are counted separately. Group counts include implicit singletons, and explicit `rec` counts come from the encoded headers. Unreferenced private types exclude instruction, declaration and type-dependency reachability, with group membership excluded from the reachability graph. Same-shape counts compare composite structure and field mutability with exact reference operands, except a reference to the type itself. They identify candidates and include types whose nominal differences remain significant. [Section analysis script](../demo/profile_w8.py)

| Fixture and optimizer | Type entries func / struct / array | Groups total / explicit / max members | Unreferenced private | `sub` / `sub final` | Same shape func / struct / array |
|---|---:|---:|---:|---:|---:|
| TLA WasmGC W7 | 844 / 370 / 69 | 1,244 / 31 / 10 | 0 | 90 / 61 | 3 / 3 / 0 |
| TLA WasmGC v133 | 520 / 357 / 67 | 905 / 31 / 10 | 5 | 90 / 61 | 10 / 3 / 0 |
| Self library WasmGC W7 | 476 / 173 / 45 | 674 / 12 / 10 | 0 | 23 / 25 | 1 / 4 / 0 |
| Self library WasmGC v133 | 262 / 157 / 41 | 440 / 12 / 10 | 5 | 23 / 25 | 3 / 4 / 0 |
| pprof WasmGC W7 | 487 / 181 / 40 | 687 / 13 / 10 | 0 | 25 / 37 | 1 / 2 / 0 |
| pprof WasmGC v133 | 282 / 167 / 37 | 465 / 13 / 10 | 2 | 25 / 34 | 8 / 2 / 0 |

Instrumented W7 builds trace the original function indices through outlining, ICF, DCE and packing. The resulting counts are in `demo/out/w7-function-provenance.json`. Single-use counts track direct call sites, exclude exported or address-taken definitions and identify the subset with at most 12 printed instruction lines. These counts are candidates for review. Exact inlining also depends on recursion, argument bindings and encoded size.

| Fixture | W7 / v133 definitions | W7 sequence helpers | W7 similar thunks / helpers | W7 cold outline helpers | W7 single-use / small single-use |
|---|---:|---:|---:|---:|---:|
| TLA WasmGC | 1,032 / 615 | 173 | 13 / 15 | 1 | 228 / 26 |
| Self library WasmGC | 568 / 316 | 76 | 5 / 4 | 0 | 162 / 13 |
| pprof WasmGC | 567 / 321 | 79 | 3 / 5 | 3 | 157 / 10 |

Pre-existing definitions account for the rest of the gap after removing those categories from W7's definition counts. On the three modules, v133 retained no definition in the private direct single-use category. W8 removed 124, 97 and 90 function type entries and 139, 119 and 111 definitions respectively.

| Fixture | Type B W7 → W8 / v133 | Function B W7 → W8 / v133 | Code B W7 → W8 / v133 | Total W8 − v133 B |
|---|---:|---:|---:|---:|
| TLA WasmGC | 12,809 → 11,729 / 9,753 | 2,034 → 1,756 / 1,197 | 233,753 → 233,268 / 235,997 | −170 |
| Self library WasmGC | 6,287 → 5,462 / 4,207 | 1,113 → 878 / 627 | 131,581 → 130,730 / 132,251 | −16 |
| pprof WasmGC | 6,486 → 5,660 / 4,458 | 1,107 → 884 / 634 | 131,461 → 130,575 / 127,898 | +4,125 |

The Type and Function sections remain larger than v133 on all three fixtures. Smaller Code sections put the two target modules below v133 in total bytes. The pprof gap moved from 6,054 B to 4,125 B, with 2,677 B of remaining Code difference.

The ledger below reports direct encoded savings at each pass. The late inlining entry includes its local cleanup, dead-argument analysis and DCE. Outlining sees different inputs after inlining, so differences between the W7 and W8 ledgers include interactions.

| `-Oz` pass | TLA WasmGC B | Self library WasmGC B | pprof WasmGC B |
|---|---:|---:|---:|
| `wasmgc-private-types` | 0 | 0 | 0 |
| `wasmgc-closed-fields` | 0 | 0 | 23 |
| `wasmgc-inline-signatures` | 2,134 | 1,879 | 1,585 |
| `outline-sequences` | 13,203 | 7,325 | 5,580 |
| `pack-type-indices` | 3,677 | 965 | 1,510 |

The SCC rewrite keeps complete groups reached from the interface or from concrete casts and typed calls. It also checks the new canonical classes for collisions with those groups before deduplication. Singleton closed types can use the implicit final form once there are no declared descendants. Dependency-first canonicalization uses the already canonicalized predecessor keys, so exact group deduplication reaches closure in one traversal. The rewrite reclaims dead groups and checks encoded size and binary semantics before acceptance. The three main corpus outputs produced no direct savings from this pass, consistent with the low count of same-shape candidates and the observed group constraints.

Closed struct families share read/write information by inherited slot. The optimizer can tighten mutable fields and prune unread trailing fields, including when uses name a supertype or a descendant. Boundary-reachable families and aliased types remain protected. The non-trailing field remapping and constant propagation in `wasmgc-type-refine` retain their stricter protection of inheritance. Type changes must preserve existing recursive type equivalences.

## W7 pass profile

W6 and W7 were built with monotonic timers around pass execution and byte accounting. Each entry sums all rounds, then takes the median of five runs after warm-up. Percentages use the instrumented end-to-end CLI median and exclude optimizer work outside the pass wrappers.

| Instrumented W7 fixture | Wall ms | Five largest passes (ms and share) |
|---|---:|---|
| Self library WasmGC | 657.59 | `local-dse` 85.27 (13.0%), `cse-v2` 70.39 (10.7%), `coalesce-locals` 52.72 (8.0%), `outline-sequences` 47.77 (7.3%), `local-opt` 43.26 (6.6%) |
| TLA Linear | 2,006.18 | `local-dse` 334.14 (16.7%), `cse-v2` 233.13 (11.6%), `coalesce-locals` 158.37 (7.9%), `local-cse` 139.95 (7.0%), `merge-funcs (ICF)` 117.99 (5.9%) |
| TLA WasmGC | 1,487.84 | `local-dse` 186.91 (12.6%), `cse-v2` 144.62 (9.7%), `outline-sequences` 121.73 (8.2%), `local-opt` 112.18 (7.5%), `coalesce-locals` 110.76 (7.4%) |

The historical self-library timing rose from 844.74 ms to 1,102.91 ms. The instrumented rerun returned 691.77 ms for W6 and 657.59 ms for W7, while `outline-sequences` took 3.89 ms more and type packing took 1.50 ms more. The recorded 258.17 ms increase could not be attributed to a pass from these samples. For TLA WasmGC, W7 outlining spent 22.72 ms more than W6. W8 reduces liveness work for functions without writes, reuses read-only exit sets during backward analysis, defers CSE overlap allocation, uses exact byte keys for ICF and avoids materializing binary packing candidates.

## W8 pass timings

The instrumented builds measure the pass and its byte accounting across all rounds. The raw W7 and W8 samples are in `demo/out/w7-pass-profile.json` and `demo/out/w8-pass-profile.json`. W8 runs later WasmGC ICF chains together so intermediate function-index rewrites do not trigger extra whole-pipeline sweeps. The wide outline search uses repeated short prefixes to skip long windows that cannot repeat.

| Fixture | Pass | W7 ms | W8 ms |
|---|---|---:|---:|
| Self library WasmGC | `local-dse` | 85.27 | 52.68 |
| Self library WasmGC | `cse-v2` | 70.39 | 48.48 |
| Self library WasmGC | `coalesce-locals` | 52.72 | 36.24 |
| Self library WasmGC | `local-cse` | 31.52 | 24.45 |
| Self library WasmGC | `merge-funcs (ICF)` | 34.35 | 47.42 |
| Self library WasmGC | `outline-sequences` | 47.77 | 77.57 |
| Self library WasmGC | `wasmgc-private-types` | — | 1.93 |
| Self library WasmGC | `wasmgc-closed-fields` | — | 1.17 |
| Self library WasmGC | `wasmgc-inline-signatures` | — | 34.81 |
| TLA Linear | `local-dse` | 334.14 | 356.25 |
| TLA Linear | `cse-v2` | 233.13 | 301.84 |
| TLA Linear | `coalesce-locals` | 158.37 | 230.74 |
| TLA Linear | `local-cse` | 139.95 | 229.40 |
| TLA Linear | `merge-funcs (ICF)` | 117.99 | 290.62 |
| TLA Linear | `outline-sequences` | 75.22 | 178.13 |
| TLA WasmGC | `local-dse` | 186.91 | 162.88 |
| TLA WasmGC | `cse-v2` | 144.62 | 122.50 |
| TLA WasmGC | `coalesce-locals` | 110.76 | 113.46 |
| TLA WasmGC | `local-cse` | 62.15 | 79.53 |
| TLA WasmGC | `merge-funcs (ICF)` | 80.61 | 241.21 |
| TLA WasmGC | `outline-sequences` | 121.73 | 298.61 |
| TLA WasmGC | `wasmgc-private-types` | — | 7.77 |
| TLA WasmGC | `wasmgc-closed-fields` | — | 9.01 |
| TLA WasmGC | `wasmgc-inline-signatures` | — | 149.89 |
| pprof WasmGC | `local-dse` | 66.84 | 67.79 |
| pprof WasmGC | `cse-v2` | 66.45 | 64.05 |
| pprof WasmGC | `coalesce-locals` | 42.06 | 48.19 |
| pprof WasmGC | `local-cse` | 24.88 | 31.68 |
| pprof WasmGC | `merge-funcs (ICF)` | 31.97 | 68.91 |
| pprof WasmGC | `outline-sequences` | 52.48 | 143.83 |
| pprof WasmGC | `wasmgc-private-types` | — | 3.04 |
| pprof WasmGC | `wasmgc-closed-fields` | — | 19.94 |
| pprof WasmGC | `wasmgc-inline-signatures` | — | 61.25 |

## Sprint W7 same-host measurements

The ten fixtures use the same input bytes for W6 (`22e7177`), W7 and Binaryen v133. Each row reports encoded bytes and the median of five native CLI wall-time measurements after one warm-up. The comparison ran on Windows x64 with Node.js 24.14.1, wasm-tools 1.264.0 and the same Binaryen feature flags for every input. The raw samples and input SHA-256 hashes are in `demo/out/corpus/results.json`.

| Fixture | Input B | W6 B / ms | W7 B / ms | Binaryen v133 B / ms |
|---|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` | 10,285 | 7,967 / 72.40 | 7,967 / 53.60 | 6,928 / 100.68 |
| `moonbit-kernel-wasmgc.wasm` | 5,988 | 4,574 / 35.18 | 4,574 / 33.44 | 4,180 / 68.04 |
| `moonbit-self-cli-wasm.wasm` | 419,023 | 294,459 / 1712.66 | 294,459 / 1539.28 | 287,204 / 1158.31 |
| `moonbit-self-lib-wasmgc.wasm` | 204,727 | 153,168 / 844.74 | 152,151 / 1102.91 | 150,256 / 832.67 |
| `moon-tla-wasm.wasm` | 822,436 | 584,537 / 4237.82 | 584,537 / 4415.65 | 593,526 / 2407.92 |
| `moon-tla-wasm-gc.wasm` | 353,022 | 273,833 / 2166.34 | 269,417 / 2075.97 | 267,744 / 1631.68 |
| `moon-zk-wasm.wasm` | 536,404 | 374,116 / 1861.60 | 374,116 / 1586.43 | 381,247 / 1060.73 |
| `moon-zk-wasm-gc.wasm` | 19,909 | 15,555 / 87.66 | 15,465 / 64.38 | 14,814 / 156.46 |
| `moon-pprof-wasm.wasm` | 639,246 | 453,945 / 1691.90 | 453,945 / 1871.10 | 443,862 / 1252.95 |
| `moon-pprof-wasm-gc.wasm` | 183,640 | 153,256 / 626.24 | 150,531 / 667.99 | 144,477 / 1277.67 |

W7 is faster than W6 on six fixtures, with a median per-fixture change of -4.57%. The sum of the ten individual medians is 13.411 s for W7, 13.337 s for W6 and 9.947 s for Binaryen v133. The self library's WasmGC run rises 30.56% and linear TLA rises 4.20%. WasmGC TLA falls 4.17%. [W7 size drivers](#w7-size-drivers)

## Sprint W6 same-host measurements

W6 and `2c02e5b` were built on the same Windows x64 host. Each timing is the end-to-end native CLI median of five runs after one warm-up. The three optimizers received identical input bytes for each comparison. The historical three-preset measurements are in the README at `22e7177`.

| Fixture (original B / defined functions) | Preset | 2c02e5b B / funcs / ms | W6 B / funcs / ms | Binaryen v133 B / funcs / ms |
|---|---|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` (10,285 / 94) | `-Oz` | 8,125 / 55 / 28.69 | 7,967 / 58 / 32.16 | 6,928 / 43 / 55.21 |
| `moonbit-kernel-wasmgc.wasm` (5,988 / 60) | `-Oz` | 4,665 / 38 / 20.04 | 4,574 / 39 / 19.77 | 4,180 / 26 / 40.00 |
| `moonbit-self-cli-wasm.wasm` (419,023 / 1,446) | `-Oz` | 315,519 / 876 / 1125.97 | 294,459 / 1,051 / 919.62 | 287,204 / 691 / 759.56 |
| `moonbit-self-lib-wasmgc.wasm` (204,727 / 857) | `-Oz` | 158,887 / 490 / 647.62 | 153,168 / 545 / 748.09 | 150,256 / 316 / 554.61 |
| `moon-tla-wasm.wasm` (822,436 / 1,991) | `-Oz` | 629,592 / 1,341 / 2046.46 | 584,537 / 1,625 / 2389.96 | 593,526 / 1,082 / 1787.34 |
| `moon-tla-wasm-gc.wasm` (353,022 / 1,406) | `-Oz` | 281,456 / 857 / 1254.98 | 273,833 / 964 / 1345.75 | 267,744 / 615 / 1333.77 |
| `moon-zk-wasm.wasm` (536,404 / 1,606) | `-Oz` | 410,195 / 1,109 / 1067.78 | 374,116 / 1,333 / 1085.53 | 381,247 / 905 / 832.44 |
| `moon-zk-wasm-gc.wasm` (19,909 / 175) | `-Oz` | 15,924 / 97 / 46.16 | 15,555 / 102 / 50.04 | 14,814 / 68 / 123.32 |
| `moon-pprof-wasm.wasm` (639,246 / 1,847) | `-Oz` | 487,127 / 1,154 / 1351.02 | 453,945 / 1,420 / 1367.23 | 443,862 / 883 / 1122.42 |
| `moon-pprof-wasm-gc.wasm` (183,640 / 794) | `-Oz` | 156,190 / 487 / 534.33 | 153,256 / 533 / 599.00 | 144,477 / 321 / 1185.15 |

W6 saves 152,270 B at `-Oz` across the ten fixtures. The summed size gap to Binaryen v133 is 21,172 B, down from 173,442 B. W6 is faster than Binaryen on 8/10 fixtures at `-O2` and 4/10 at `-Oz`. The median per-fixture time change from `2c02e5b` is +0.08% at `-O2` and +7.82% at `-Oz`. The largest `-Oz` slowdown is 16.78% on `moon-tla-wasm.wasm`.

The ledger totals each pass's signed changes across all rounds. Positive values are savings. Cleanup and index packing see different inputs after helpers and thunks are introduced, so differences in their totals also include pass interactions.

| Pass | Linear self CLI 2c02e5b → W6 (B) | WasmGC self library 2c02e5b → W6 (B) |
|---|---:|---:|
| `merge-similar` | +6,480 → +7,489 | +492 → +492 |
| `merge-similar-calls` | +0 → +3,951 | +0 → +196 |
| `outline` | +0 → +0 | +0 → +0 |
| `outline-sequences` | +0 → +15,843 | +0 → +6,036 |
| `cfg-merge` | +490 → +510 | +385 → +385 |
| `simplify-cfg` | +1,549 → +1,549 | +494 → +494 |
| `const-fold+peephole` | +10,482 → +10,510 | +3,045 → +3,096 |
| `local-opt` | +1,503 → +1,503 | +1,463 → +1,463 |
| `module-dce` | +68,499 → +68,558 | +47,926 → +47,926 |
| `pack-func-indices` | +2,809 → +3,069 | +2,310 → +1,752 |
| `pack-type-indices` | +0 → +0 | +997 → +976 |

## Sprint W4 gap attribution

The baseline was built from `7d244da`. The sections below compare it with Binaryen v133 at `-Oz` on the same inputs. Positive values are bytes or functions that the MoonBit baseline retained beyond the reference.

| Fixture | Total gap B | Defined functions | Code B | Type B | Data B | W4 remaining B |
|---|---:|---:|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` | 1,357 | 18 | 1,369 | 31 | 13 | 1,197 |
| `moonbit-kernel-wasmgc.wasm` | 780 | 19 | 679 | 148 | 0 | 485 |
| `moonbit-self-cli-wasm.wasm` | 30,281 | 269 | 28,909 | 199 | 372 | 28,315 |
| `moonbit-self-lib-wasmgc.wasm` | 14,362 | 297 | 11,227 | 2,539 | 0 | 8,631 |
| `moon-pprof-wasm.wasm` | 45,226 | 380 | 42,770 | 399 | 469 | 43,265 |
| `moon-pprof-wasm-gc.wasm` | 17,166 | 293 | 13,888 | 2,533 | 0 | 11,713 |
| `moon-tla-wasm.wasm` | 34,891 | 350 | 33,009 | 217 | 670 | 33,306 |
| `moon-tla-wasm-gc.wasm` | 24,098 | 416 | 19,415 | 3,695 | 0 | 13,055 |
| `moon-zk-wasm.wasm` | 31,075 | 293 | 29,276 | 381 | 431 | 28,158 |
| `moon-zk-wasm-gc.wasm` | 1,994 | 57 | 1,512 | 461 | 0 | 1,076 |

Each column below disables a pass family from Binaryen's default `-Oz` schedule. The cells show the resulting difference in bytes and defined functions relative to full Binaryen. Pass interactions make these results non-additive. A zero can also mean the default schedule omitted the requested pass. [Profiling script](../demo/profile_w4.py)

| Fixture | Inline | Signature | GC fields | Local types / casts | CFG / instructions | Similar / ICF / outline | Data / type layout |
|---|---:|---:|---:|---:|---:|---:|---:|
| `moonbit-kernel-wasm.wasm` | +197 / +40 | +106 / +0 | +0 / +0 | +0 / +0 | +1,004 / +1 | +76 / +3 | +34 / +0 |
| `moonbit-kernel-wasmgc.wasm` | +598 / +28 | +83 / +0 | +178 / +0 | +3 / +0 | +927 / +0 | +74 / +1 | +0 / +0 |
| `moonbit-self-cli-wasm.wasm` | -584 / +597 | +6,933 / +13 | +0 / +0 | +0 / +0 | +16,254 / +18 | +39,013 / +97 | +402 / +0 |
| `moonbit-self-lib-wasmgc.wasm` | +10,207 / +460 | +1,587 / +8 | +608 / +0 | -852 / +2 | +11,218 / +11 | +7,065 / +21 | +0 / +0 |
| `moon-pprof-wasm.wasm` | +7,175 / +754 | +9,009 / +16 | +0 / +0 | +0 / +0 | +18,558 / +20 | +48,553 / +127 | +626 / +0 |
| `moon-pprof-wasm-gc.wasm` | +8,795 / +419 | +3,316 / +4 | +1,738 / +0 | +14 / +0 | +12,869 / +9 | +4,969 / +4 | +0 / +0 |
| `moon-tla-wasm.wasm` | +11,461 / +681 | +5,317 / +15 | +0 / +0 | +0 / +0 | +17,473 / +18 | +50,895 / +124 | +714 / +0 |
| `moon-tla-wasm-gc.wasm` | +12,617 / +601 | +3,758 / +1 | +942 / +1 | +159 / +0 | +19,681 / +9 | +10,795 / +13 | +0 / +0 |
| `moon-zk-wasm.wasm` | +10,474 / +589 | +4,282 / +14 | +0 / +0 | +0 / +0 | +23,892 / +22 | +27,898 / +57 | +590 / +0 |
| `moon-zk-wasm-gc.wasm` | +1,756 / +98 | +148 / +0 | +157 / +0 | +39 / +0 | +1,516 / +0 | +35 / +0 | +0 / +0 |

Inlining drives most of Binaryen's function-count reduction. Disabling it on the linear self CLI leaves 597 additional definitions and yields 584 fewer bytes. CFG and instruction passes add 16,254 B when disabled on that module, and the similar-function and ICF family adds 39,013 B. On the GC self library, disabling inlining adds 10,207 B and disabling local CFG and instruction passes adds 11,218 B. Several GC fixtures also have kilobyte-scale type-section gaps. The data and type layout ablation has little effect in this Binaryen preset.

The MoonBit pass ledger sums the direct signed byte differences over all rounds. The inliner adds bytes to callers, and module DCE subsequently recovers unreachable bodies and type groups. DCE also receives work from other transformations, so its total cannot be attributed exclusively to inlining.

| Pass | Self CLI Linear 7d244da → W4 (B) | Self library WasmGC 7d244da → W4 (B) |
|---|---:|---:|
| `dae` | -501 → +1,915 | -655 → -162 |
| `wasmgc-struct-inference` | +0 → +0 | +0 → +0 |
| `wasmgc-local-subtyping` | +0 → +0 | +0 → +0 |
| `inline` | -37,047 → -63,247 | -7,925 → -40,314 |
| `module-dce` | +39,835 → +68,499 | +10,393 → +47,926 |
| `const-fold+peephole` | +11,707 → +10,482 | +3,245 → +3,045 |
| `merge-similar` | +7,146 → +6,480 | +127 → +492 |
| `outline` | +0 → +0 | +0 → +0 |
| `pack-type-indices` | +0 → +0 | +0 → +997 |

Disabling one W4 pass with the existing CLI flags gives the following end-to-end differences from W4 alone. These results include subsequent cleanup and its interactions with the disabled pass. The four results passed the MoonBit binary validator.

| W4 `-Oz` flag | Self CLI Linear extra B / definitions | Self library WasmGC extra B / definitions |
|---|---:|---:|
| `--no-inline` | +1,259 / +378 | +4,761 / +289 |
| `--no-dae` | +2,839 / +10 | +3,102 / +6 |

Struct inference has no direct byte entries on these ten inputs and is exercised by the directed closure tests. Local subtyping saves 3 B directly on the TLA WasmGC probe. Type packing saves 4,067 B on that probe and 1,583 B on the pprof WasmGC probe.

## Optimization scope

- **Signatures.** The optimizer prunes interior arguments when it can isolate their producers at every call site. It can also fold uniform numeric arguments and prune discarded results, including multivalue results. It preserves effectful producers, indirect and exported signatures, and incoming tail-call signatures. Multi-value producers spanning argument positions and signatures shared with address-taken functions remain open.
- **Inlining.** Single-use callees credit their encoded body and function-section entry after accounting for parameter bindings, local declarations and the caller body-length prefix. Processing callees before callers removes more of a call chain in one round. Stack-only sites retain the speed preset's one-byte allowance for multiply referenced callees. Both the speed and size presets can consider larger private callees during late cleanup. Try-table bodies, tail-calling callees and direct recursion cycles remain outside the inliner.
- **WasmGC.** Private immutable struct fields can narrow to construction-site reference types. Single-target closure calls can be directized through private recursive groups and through mutable fields with no stores. Local subtyping requires definite assignment and non-null writes. Reachability removes unused declarations while preserving live `ref.func` and heap object identity. Global flow analysis across aliases, escaped type families, arrays and fields with post-construction stores, and scalar replacement through aliases or across control-flow joins remain open.
- **Scalar and control-flow.** Local CSE and CSE v2 reuse bounded expression patterns, sink single-use pure local producers and hoist selected repeated expressions in straight-line regions. W4 discards selected unused structured results and merges consecutive branches with the same destination. W6 removes bounded pure expressions whose results are dropped and lowers selected branch-only ifs to br_if. Value numbering across blocks and general multivalue control-flow reshaping remain open.
- **Code layout.** Similar functions can share numeric and SIMD literals, immutable globals and two-way direct call dispatch with matching signatures. Identical argument vectors share a parameter. The optimizer preserves observable function identity and can bypass single-use private thunks. At `-Oz`, the outliner looks for repeated straight-line sequences, derives stack and local parameter types, and retains a rewrite after an exact size check and core binary validation. Control transfers and local writes delimit these regions. The speed and size presets also pack WasmGC type indices subject to recursive group dependencies and measured encoded savings. W21 also packs defined globals by static access frequency while preserving initializer dependencies. Imported globals keep their indices. Packing requires a ULEB128 width boundary, predicted savings on global references and a smaller encoded module. Retained custom sections block packing except at `-O1`, which allows `name`, `producers` and `license` (also `target_features` on W22). The pass remaps global names in subsection 7, preserves other subsections and skips reordering if it cannot safely parse the global name map. It does not restore names discarded by earlier passes.
- **Constant expressions.** Immutable scalar and static reference globals can be propagated. Heap allocations keep their original identity. More extended constant expressions can be evaluated where the optimizer can preserve traps and identity.

## Static validation

`validate_bytes(bytes)` validates binary encoding and module semantics. `validate_module(mod)` checks an in-memory module. Both APIs raise `WasmError` on the first error. The native CLI uses `moon-wasm-opt validate FILE.wasm --format json` for a JSON diagnostic and exits with `0` on acceptance or `1` on rejection. The browser tests the input and output locally with both the MoonBit validator and `WebAssembly.validate()`.

The validator covers core instructions, WasmGC recursive groups and declared subtyping, tail calls, bulk memory, SIMD and relaxed SIMD, and current exception handling with `try_table` and `throw_ref`. It also checks 32-bit and 64-bit memory and table indices and multi-memory operands. The scope is core Wasm binaries. WAT text grammar, component semantics, legacy exception opcodes, atomic instructions, and experimental encodings such as shared GC and custom page sizes are outside this validator. Function bodies have a 128 KiB binary limit, local declarations have a 50,000-local limit, and declared chains have a 63-level subtyping limit. Engine-specific resource limits outside these checks can differ.

On spec snapshot `4be0857b2e017869ed4c1e7e834a08bdada5caf8`, all 266 WAST suites were examined with `wasm-tools 1.264.0`. Both validators accepted 2,555 legal modules and rejected 2,764 `assert_invalid` and 712 binary `assert_malformed` cases. There were zero binary verdict differences. The parser rejected 1,287 malformed WAT inputs before it could produce a binary, accepted four known malformed WAT inputs, and could not convert 12 legacy exception cases. The report records each case and source line in `demo/out/validate-spec-results.json`. [Spec results and parser exceptions](../README.md#3-官方-webassembly-规范对拍)

## W7 size drivers

For `-Oz`, W7 removes 8,248 B across four WasmGC outputs relative to `22e7177`. The other six outputs match W6 in size. On `moon-tla-wasm-gc` the Code section is 2,244 B smaller than Binaryen v133, while the Type and Function sections are 3,056 B and 837 B larger. The final gap is 1,673 B (0.62%). On the WasmGC self library the corresponding deltas are −670 B for Code, +2,080 B for Type and +486 B for Function. It remains 1,895 B (1.26%) larger. For `moon-pprof-wasm-gc`, Code still accounts for 3,563 B of the 6,054 B gap, with Type and Function adding 2,028 B and 473 B.

On the linear self CLI, Code accounts for 5,811 B of the 7,255 B gap. On linear pprof it accounts for 7,532 B of 10,083 B, with Global, Function and Element adding 751 B, 591 B and 481 B. Linear TLA and zk are 8,989 B and 7,131 B smaller than Binaryen respectively, led by smaller Code sections. Section figures come from inspecting the encoded outputs.

## Reference interpreter

The interpreter validates Core binaries and runs start functions, multivalue control flow, tail calls, bulk operations, 32-bit and 64-bit memories and tables, GC structs, arrays, i31, typed references, exception references, SIMD and relaxed SIMD. Relaxed operations select a deterministic permitted result. WASI, shared memory, atomics and the legacy exception proposal remain outside the execution scope.

`run_wasm_bytes` runs a single invocation. `instantiate_module` and `instantiate_wasm_bytes` accept a host resolver for functions and globals. For linking, create an `InterpStore`, optionally call `install_spectest()`, then use `instantiate(bytes)` and `register(name, instance)`. Functions retain their defining module. Globals, memories, tables and tags retain their identity through re-exports. The linker interns recursive groups across the store, checks declared supertypes, requires invariant table elements and mutable globals, and compares current sizes and declared maxima. Stores isolate references. Host `externref` and `anyref` handles use the same string IDs within a store.

`run --session FILE` accepts the ordered JSON commands emitted by the [execution oracle](../demo/verify_interp.py). A module uses `path` and an optional `name`. A definition validates without instantiation. An instance uses `module` to select a definition and `name` for the new instance. A registration binds `as` to the selected or current instance. Calls and reads use `func` with typed `args` or `global`. The CLI returns observations in order, including traps from negative module assertions, and Python checks them against the original expectations. The spectest print exports consume their typed arguments silently. Browser execution uses a worker with an outer timeout.

Fuel resets for each exported call and covers all linked frames. The default guest call depth is 512. Each memory defaults to a 1,024-page budget, even with 64-bit addressing. Locals, tables and individual GC arrays have element limits. The store retains modules for the session because a trapped initializer may already have published a function in a shared table. MoonBit manages host storage.

W15 examined all 266 files at spec commit `4be0857b2e017869ed4c1e7e834a08bdada5caf8`. Of these, 256 ran commands and 231 exercised runtime assertions. Seven contained no execution directives and three had no convertible executable module. **58,007 assertions passed, 70 were skipped and zero failed.** The original 78 suites passed 21,172 assertions, including eight additional link checks. All 1,448 previously skipped assertions ran.

The [Node adapter](../demo/interp_oracle.cjs) carries vectors as pairs of i64s, preserves float bits and tests null exception references within Wasm. V8 agreed on 58,005 assertions. In two `array.init_elem` cases both ranges overflowed. MoonBit reported the specified array bounds trap and V8 reported element segment bounds first. These two count as spec-only. V8 also rejected three uninstantiated definitions and one module with sizes above its implementation limits. These four commands are recorded separately from assertions. The report retains per-suite diagnostics under `node_limits` and `parser_notes`.

The only runtime skips were assertions depending on five legacy exception modules that wasm-tools 1.264.0 could not convert. The oracle retries individual directives and records both module and assertion lines.

| Under `test/legacy/exceptions/core/` | Return | Exception | Trap | Skipped |
| --- | ---: | ---: | ---: | ---: |
| `rethrow.wast` | 5 | 7 | 0 | 12 |
| `throw.wast` | 2 | 5 | 0 | 7 |
| `try_catch.wast` | 25 | 4 | 2 | 31 |
| `try_delegate.wast` | 13 | 7 | 0 | 20 |
| Total | 45 | 23 | 2 | 70 |

Build with `moon build --target native --release --deny-warn cmd/main`. With the pinned spec checkout in `.spec-oracle`, run `python demo/verify_interp.py` for the full gate or add `--spec-only` for the official tests. CI uses `python demo/verify_interp.py --spec-dir .spec-oracle --cases-per-profile 10 --jobs 4` with the same official coverage.

Both real kernels agreed on 32 calls each. The self-hosted GC library agreed on five seed checksums, in seed order 0, 1, 42, −1337 and 99999, yielding 14502, 14919, 14920, 15015 and 15181. All 540 generated modules, 180 per Core, multivalue and GC profile, matched on 8,640 calls, including 575 traps. Each call compares the original and `-Oz` across both engines. The detailed report is `demo/out/interp-results.json`.

## WAT text and binary round-trips

`moon-wasm-opt parse input.wat --out input.wasm --validate` assembles and validates a core module. `moon-wasm-opt print input.wasm --out input.wat` produces a complete module for reassembly. The library offers the same operations through `parse_wat_module`, `parse_wat_module_bytes`, `wat_to_wasm`, `print_wat_module` and `wasm_to_wat`. The parser bounds nested text expressions to 511 parenthesized levels and nested instruction parsing to 384 levels.

Printing normalizes the text and may change binary encodings, including non-minimal LEB128 fields, empty sections, and redundant DataCount sections. Raw custom payloads can be carried as `@custom` annotations. The existing encoder emits custom sections after standard sections. WAT comments, formatting, and source-level custom annotation semantics such as `@name` and branch hints are outside the round-trip guarantee.

WAST script commands, component syntax, legacy exception operators, and threads or experimental proposal operators outside the binary validator's scope are outside the core WAT API. The compatibility check uses the pinned spec snapshot in CI. [Official WAT oracle](../demo/verify_wat.py)

The WAT gate examined 266 suites with `wasm-tools 1.264.0`. It passed 2,555 binary round-trips and 2,453 direct text modules. All 1,291 malformed quoted WAT cases produced a line-and-column diagnostic. Nine V8 suites exercised 117 round-tripped and 98 directly assembled modules, with 3,121 returns and 84 traps matching on each path. The 19 extra V8 modules on the round-trip path came from embedded binaries. Five legacy positive cases and seven legacy negative cases could not be converted. The 19 `assert_malformed_custom` directives are recorded outside the core WAT gate. [WAT results](../README.md#4-官方-wat-双向对拍)

## Runtime and corpus validation limits

- The corpus includes the four repository fixtures and six release artifacts from `moon-tla`, `moon-zk` and `moon-pprof`. The sibling WasmGC artifacts expose deterministic library probes. The sibling linear Wasm artifacts exercise their actual CLIs. Each runtime comparison covers the selected inputs and observable results.
- The reference runs use the same Binaryen feature flags for each preset. On both core kernels, Binaryen v133 merges a pair of distinct exported function objects at each measured preset. The numerical results and NaN checks still agree. The corpus records those six cases separately from fully equivalent output.
- The official spec oracle compares observed returns, traps and link failures. Its runtime limits include unembeddable reference actions and assertions for exhaustion and exception payloads. The W4 runtime fixture checks a caught exception payload, a null-receiver trap, heap identity, host argument evaluation, and discarded multivalue results.

## Deterministic property testing

The pure MoonBit generator builds import-free modules from an explicit UInt64 seed. The default test uses up to 8 functions and 4 levels of nesting per module. Each module exposes `run(i32)`, with scalar integer or float results or an `(i32, i64)` pair. Calls use acyclic internal call chains and in-bounds indirect dispatch, loops have at most eight iterations, and the entry resets its mutable global on every invocation. The profiles exercise core control flow and variables, multivalue blocks, WasmGC objects and subtypes, and integer SIMD. [Property runner](../demo/verify_property.py)

The W7 rerun used the W5 seeds 0–4,999 in four contiguous ranges of 1,250 modules (core, multivalue, GC, SIMD). MoonBit, wasm-tools 1.264.0, and Node.js 24.14.1 accepted 5,000 originals, 5,000 results for each of `-O1`, `-O2`, `-Os`, and `-Oz`, and 500 reassembled WAT modules (125 per profile). The optimized modules matched on 299,768 returns and 20,232 traps. The WAT round-trips matched on 7,435 returns and 565 traps. There were zero validation or execution discrepancies, so the run produced zero compiler fixes or reproduction seeds. The results are recorded in `demo/out/property-results.json`.

The oracle compares JS-visible numeric results and checks each multivalue component separately. It distinguishes negative zero, treats NaNs as the same JS value, and compares V8 trap messages. Coverage is limited to the selected seeds, the 16 inputs per module, and the seeded instruction families. Linear memory operations, host imports and reference identity, exception handling, recursive calls and relaxed SIMD are outside this generator's scope. The WAT sample starts from the original binaries and checks reassembled modules by validation and execution.

## Browser workbench acceptance

Headless Edge 158.0.4370.61 and Chrome 158.0.8127.89 passed the same Playwright run against the locally served Pages assets. Both loaded all four built-in fixtures and checked input and output verdicts from the MoonBit validator and `WebAssembly.validate()`, the size report, and visible waterfall and treemap SVGs. A WAT edit assembled and optimized automatically, folding `40 + 2` to `42`. The malformed edit reported line 2, column 9. The page now declares an inline favicon to eliminate the observed `/favicon.ico` 404. The component route reads the embedded module and WIT summary, rejects a truncated upload and returns to a Core sample. The run panel also checks the MoonBit interpreter on the input module and browser WebAssembly on its optimized output. Both return 42. Both browsers recorded zero console errors, console warnings, and uncaught page errors. [Browser acceptance script](../demo/playground_browser.js)

This run covers the built-in and WAT editor flows at a desktop viewport. Export downloads, touch layouts, other browser engines and the deployed GitHub Pages URL are outside the acceptance run.

## Component Model

`decode_component(bytes)` and `inspect_component(bytes)` read the pre-standard version 0x0d, layer 1 binary. They handle section IDs 0–12, including the gated start and value encodings in the binary explainer. Each report includes absolute section offsets and payload sizes, nested components, core module bytes and validation results, and import, export, alias, instantiation and canonical ABI dependency edges. The WIT-style summary resolves names within interfaces and can show indexed type references for anonymous types. [Component binary format](https://github.com/WebAssembly/component-model/blob/main/design/mvp/Binary.md)

`moon-wasm-opt component inspect FILE.wasm --format json` returns the structured report. Its default format is Markdown. `component wit FILE.wasm` prints the interface summary. `component validate FILE.wasm --format json` applies structural, index and selected type-kind checks and validates each embedded core module with the MoonBit core validator. Errors carry an absolute offset, section name and message. The JSON inspect report can also include an embedded module's semantic validation error. Browser uploads are recognized by the binary header.

`optimize_component_bytes` and `opt-component IN.wasm --out OUT.wasm -Oz --report-format json` reuse the decoded section tree. Modules that fail the initial validation reject the input. Each candidate must pass static validation, preserve ordered import and export signatures (including recursive group identities), and shrink. Original offsets identify skipped modules. The optimizer copies unknown metadata verbatim. In preservation mode an opaque custom section blocks rewriting its subtree. In stripping mode outer metadata is still copied and any private offsets it contains may become stale.

### W22 component benchmarks

The W22 branch keeps the published version at `0.12.1`. The [name section grammar](https://github.com/WebAssembly/component-model/blob/main/design/mvp/Binary.md#name-section) associates each name with the component or an index in one of its sort spaces. Replacing a core payload leaves those indices intact. Preservation mode copies `component-name`, `producers` and `target_features` unchanged at component scope. The core metadata allowlist also includes `target_features`. Unknown component metadata blocks its subtree in preservation mode. With stripping enabled, private offsets in retained component sections can still become stale.

Resource handles and canonical resource operations must refer to resource types. Scoped component and instance types reject concrete resource definitions. Tests exercise `own`, `borrow`, `resource.new/drop/rep`, a lifted start function after three canonical core functions, recursive ABI identity, opaque child metadata and three length fields shrinking from three bytes to one. Structural checks do not establish resource lifetimes or full canonical ABI conformance.

[The oracle](../demo/verify_component.py) ran on Windows x64 with moon 0.1.20261126, Node 24.14.1 and wasm-tools 1.227.1. Two runs with both CLI hosts took 22.90 and 43.61 seconds. All 27 outputs passed validation and exact WIT comparison. The ten negative cases were rejected. The existing six synthetic components include wasm-tools `component new` output. The three new inputs use [named shells](../demo/component_fixtures.py) assembled with wasm-tools and the original four repository binaries. The oracle compares non-payload sections byte for byte, checks module boundaries against objdump and verifies stripped shrinkage for each application core. The CI-pinned wasm-tools 1.264.0 was not run locally for W22.

Node loads every extracted core. The Linear adapter calls the real kernel. The GC child exports `fib` and the parent lifts `self_opt_checksum`. Each kernel passes 32 calls plus NaN and identity checks, and the self library matches five seeds per preset. The CLI uses Preview1, MoonBit async and externref imports. The generated signature shim supplies structural wiring. [The Node host](../demo/component_cli.cjs) provides argument handling, Preview1 stdio and synchronous completion of serial file jobs in isolated directories. Node and moonrun each compare exit status, stdout, stderr and any emitted bytes for help, invalid command, inspect, roundtrip and optimization. This does not test a standalone WASI Preview 2 command, concurrent I/O, arbitrary host imports or a component runtime.

[The independent benchmark](../demo/benchmark_component.py) uses six components with two modules each. It adds the two CLI shells and a joint GC probe component from the SHA-256-pinned W10 moon-tla and moon-zk artifacts. The moon-zk source snapshot was dirty as recorded in [the manifest](../demo/w10-inputs.json). The additional components and the Binaryen outputs receive validation and WIT comparison only. Each direct `wasm-opt -Oz` invocation exited 1 at byte 8 with `this looks like a wasm component, which Binaryen does not support yet`. The v133 measurements include recursive extraction, one process per core and binary reassembly using `--all-features --disable-custom-descriptors --disable-compact-imports`. They apply no import or identity guard beyond the checks described above.

Inputs total 2,381,606 B (2,379,869 B stripped). Output columns include the whole component. Net savings compare both sides after recursive `wasm-tools strip --all`, including section-length changes. Every invocation starts a fresh process with file I/O. The first sample is separate from three serial rotations that alternate the starting tool. File caches are not flushed. Validation, stripping and digest checks run outside timing. The [summary](../README.md#6-component-model-对拍) sums per-file medians. Local JSON in `demo/out/component-benchmark.json` records commands' flags, tool versions, input and output hashes, per-module reports, sample order and individual timings.

| Component | Preset | Moon B | v133 B | Moon net B | v133 net B | Moon first / median ms | v133 first / median ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| linear | -O1 | 9,374 | 8,760 | 1,187 | 1,740 | 58.0 / 49.1 | 166.6 / 147.5 |
| linear | -O2 | 7,836 | 7,357 | 2,593 | 3,143 | 63.7 / 49.0 | 162.0 / 141.8 |
| linear | -Oz | 7,563 | 7,179 | 2,866 | 3,321 | 100.7 / 72.1 | 442.3 / 201.2 |
| self-gc | -O1 | 175,266 | 180,129 | 35,792 | 30,843 | 516.2 / 379.1 | 546.0 / 279.7 |
| self-gc | -O2 | 157,478 | 158,990 | 53,352 | 51,982 | 877.9 / 1,143.5 | 834.5 / 803.2 |
| self-gc | -Oz | 148,727 | 154,779 | 62,103 | 56,193 | 1,046.9 / 1,303.7 | 1,196.3 / 1,088.1 |
| wasi-cli | -O1 | 337,334 | 341,899 | 84,608 | 79,979 | 1,008.9 / 646.3 | 471.7 / 442.3 |
| wasi-cli | -O2 | 310,785 | 317,660 | 111,022 | 104,218 | 1,646.7 / 1,713.6 | 1,270.9 / 960.1 |
| wasi-cli | -Oz | 273,468 | 289,879 | 148,339 | 131,999 | 2,390.8 / 2,059.2 | 1,591.7 / 1,211.1 |
| moon-tla | -O1 | 650,241 | 691,291 | 175,114 | 134,005 | 909.2 / 1,164.6 | 756.7 / 772.5 |
| moon-tla | -O2 | 614,674 | 639,160 | 210,549 | 186,136 | 2,350.8 / 2,800.5 | 1,861.9 / 2,148.5 |
| moon-tla | -Oz | 524,369 | 596,201 | 300,854 | 229,095 | 4,183.6 / 4,830.4 | 3,001.5 / 3,205.9 |
| moon-zk | -O1 | 436,207 | 448,458 | 103,322 | 91,013 | 657.9 / 626.6 | 477.1 / 455.4 |
| moon-zk | -O2 | 407,037 | 417,637 | 132,361 | 121,834 | 1,625.3 / 1,241.8 | 994.9 / 1,461.7 |
| moon-zk | -Oz | 350,475 | 384,122 | 188,923 | 155,349 | 2,041.8 / 2,084.3 | 1,340.1 / 1,467.9 |
| pair-gc | -O1 | 310,802 | 320,256 | 62,359 | 52,808 | 584.5 / 626.2 | 412.0 / 421.6 |
| pair-gc | -O2 | 285,432 | 289,870 | 87,486 | 83,194 | 1,448.9 / 1,366.2 | 1,495.3 / 1,568.3 |
| pair-gc | -Oz | 267,946 | 282,787 | 104,972 | 90,277 | 2,184.8 / 2,396.1 | 2,281.1 / 2,227.6 |

The final CLI SHA-256 is `53ab2d2c875c279ca93c2395a345caf0f3d10ce8b1858730ab714f3d6ea45e56`. An earlier local build of the same optimizer gave identical byte totals but different timing. Summed rotating medians for Moon / v133 in ms were 1,648.0 / 1,815.1 at `-O1`, 3,586.2 / 5,063.7 at `-O2` and 6,672.4 / 7,300.3 at `-Oz`. The ordering reversed on the final build. These measurements do not establish a consistent speed advantage.

### W19 component baseline

All 18 W19 outputs passed wasm-tools component validation, exact WIT comparison and Node probes of extracted cores. All ten invalid inputs were rejected. The two new fixtures have no custom sections, so their reductions exclude metadata removal. The first four retain `component-name` under `-O1` and are copied unchanged.

| Fixture | Input B | -O1 B | -O2 B | -Oz B |
| --- | ---: | ---: | ---: | ---: |
| minimal | 268 | 268 | 219 | 219 |
| interfaces | 1450 | 1450 | 1209 | 1209 |
| nested | 393 | 393 | 334 | 334 |
| qualified | 561 | 561 | 512 | 512 |
| arithmetic | 133 | 116 | 108 | 108 |
| gc-nested | 204 | 187 | 157 | 153 |

Component parsing bounds nested component, type and value traversal at 64 levels. Full component subtype compatibility, canonical ABI signatures, resource lifetimes and value consumption semantics remain outside the structural validator. The summary is intended for inspection. Complete standalone WIT reconstruction, component text assembly, linking, component execution and cross-module optimization remain open. The external oracle covers the encodings emitted in the fixtures by wasm-tools 1.264.0. Gated proposal encodings can differ between that release and the evolving explainer. [Component oracle](../demo/verify_component.py)

## Next work

1. Extend branch and value optimization across blocks and compare the byte gains on both self-hosting fixtures.
2. Measure scalar replacement across control-flow joins and aliasing on the pprof and TLA artifacts.
3. Expand the corpus to cover host reference identity and WasmGC heap mutation across exception paths.
