# Current coverage and remaining gaps

The working tree uses package version `0.6.1`. Its optimizer, static validator, WAT tools, and size reports are implemented in MoonBit. The CLI and browser workbench use the same core library. Binaryen v133 serves as the independent size and timing reference in the benchmarks. [Benchmark and validation results](../README.md#实测验证结果)

## Same-host size and timing

The same Windows x64 host ran each CLI five times after one warm-up. The table shows the median of the end-to-end wall time at `-Oz`.

| Large fixture | Baseline B / ms | W4 B / ms | Binaryen v133 B / ms | Remaining gap B |
|---|---:|---:|---:|---:|
| `moonbit-self-cli-wasm.wasm` | 317,485 / 921.74 | 315,519 / 878.77 | 287,204 / 701.89 | 28,315 |
| `moonbit-self-lib-wasmgc.wasm` | 164,618 / 711.66 | 158,887 / 611.82 | 150,256 / 515.69 | 8,631 |

W4 saves 32,029 B across the ten `-Oz` outputs relative to `7d244da`. Binaryen still produces smaller files on all ten. W4 is closest on the TLA WasmGC probe at 5.30% above Binaryen. At `-O2`, W4 is faster than Binaryen on nine of ten artifacts and on every WasmGC artifact. The median of the ten per-artifact time changes from baseline is −1.94% at `-O2` and −5.03% at `-Oz`. The WasmGC self library takes 272.47 ms at `-O2`, 13.6% above its baseline, and the linear ZK artifact takes 1,300.33 ms at `-Oz`, 9.1% above its baseline.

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
- **Inlining.** Single-use callees credit their encoded body and function-section entry after accounting for parameter bindings, local declarations and the caller body-length prefix. Processing callees before callers removes more of a call chain in one round. Stack-only sites retain the speed preset's one-byte allowance for multiply referenced callees. The size preset can consider larger callees. Try-table bodies, tail-calling callees and direct recursion cycles remain outside the inliner.
- **WasmGC.** Private immutable struct fields can narrow to construction-site reference types. Single-target closure calls can be directized through private recursive groups and through mutable fields with no stores. Local subtyping requires definite assignment and non-null writes. Reachability removes unused declarations while preserving live `ref.func` and heap object identity. Global flow analysis across aliases, escaped type families, arrays and fields with post-construction stores, and scalar replacement of nonescaping allocations remain open.
- **Scalar and control-flow.** Local CSE and CSE v2 reuse bounded expression patterns, sink single-use pure local producers and hoist selected repeated expressions in straight-line regions. W4 discards selected unused structured results and merges consecutive branches with the same destination. Larger expression trees, value numbering across blocks and general multivalue control-flow reshaping remain open.
- **Code layout.** Similar functions share numeric literals and immutable globals through helper parameters, and single direct calls can bypass thunks. The optimizer retains observable function identity. Trap outlining uses a linear suffix scan. The size preset packs WasmGC type indices subject to recursive group dependencies and measured encoded savings. General sequence outlining and global index packing remain opportunities for size reduction.
- **Constant expressions.** Immutable scalar and static reference globals can be propagated. Heap allocations keep their original identity. More extended constant expressions can be evaluated where the optimizer can preserve traps and identity.

## Static validation

`validate_bytes(bytes)` validates binary encoding and module semantics. `validate_module(mod)` checks an in-memory module. Both APIs raise `WasmError` on the first error. The native CLI uses `moon-wasm-opt validate FILE.wasm --format json` for a JSON diagnostic and exits with `0` on acceptance or `1` on rejection. The browser tests the input and output locally with both the MoonBit validator and `WebAssembly.validate()`.

The validator covers core instructions, WasmGC recursive groups and declared subtyping, tail calls, bulk memory, SIMD and relaxed SIMD, and current exception handling with `try_table` and `throw_ref`. It also checks 32-bit and 64-bit memory and table indices and multi-memory operands. The scope is core Wasm binaries. WAT text grammar, components, legacy exception opcodes, atomic instructions, and experimental encodings such as shared GC and custom page sizes are outside this validator. Function bodies have a 128 KiB binary limit, local declarations have a 50,000-local limit, and declared chains have a 63-level subtyping limit. Engine-specific resource limits outside these checks can differ.

On spec snapshot `4be0857b2e017869ed4c1e7e834a08bdada5caf8`, all 266 WAST suites were examined with `wasm-tools 1.264.0`. Both validators accepted 2,555 legal modules and rejected 2,764 `assert_invalid` and 712 binary `assert_malformed` cases. There were zero binary verdict differences. The parser rejected 1,287 malformed WAT inputs before it could produce a binary, accepted four known malformed WAT inputs, and could not convert 12 legacy exception cases. The report records each case and source line in `demo/out/validate-spec-results.json`. [Spec results and parser exceptions](../README.md#3-官方-webassembly-规范对拍)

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

The W5 run used seeds 0–4,999 in four contiguous ranges of 1,250 modules (core, multivalue, GC, SIMD). MoonBit, wasm-tools 1.264.0, and Node.js 24.14.1 accepted 5,000 originals, 5,000 results for each of `-O1`, `-O2`, `-Os`, and `-Oz`, and 500 reassembled WAT modules (125 per profile). The optimized modules matched on 299,768 returns and 20,232 traps. The WAT round-trips matched on 7,435 returns and 565 traps. There were zero validation or execution discrepancies, so the run produced zero compiler fixes or reproduction seeds. The results are recorded in `demo/out/property-results.json`.

The oracle compares JS-visible numeric results and checks each multivalue component separately. It distinguishes negative zero, treats NaNs as the same JS value, and compares V8 trap messages. Coverage is limited to the selected seeds, the 16 inputs per module, and the seeded instruction families. Linear memory operations, host imports and reference identity, exception handling, recursive calls and relaxed SIMD are outside this generator's scope. The WAT sample starts from the original binaries and checks reassembled modules by validation and execution.

## Browser workbench acceptance

Headless Edge 158.0.4370.61 and Chrome 158.0.8127.89 passed the same Playwright run against the locally served Pages assets. Both loaded all four built-in fixtures and checked input and output verdicts from the MoonBit validator and `WebAssembly.validate()`, the size report, and visible waterfall and treemap SVGs. A WAT edit assembled and optimized automatically, folding `40 + 2` to `42`. The malformed edit reported line 2, column 9. The page now declares an inline favicon to eliminate the observed `/favicon.ico` 404. Both browsers recorded zero console errors, console warnings, and uncaught page errors. [Browser acceptance script](../demo/playground_browser.js)

This run covers the built-in and WAT editor flows at a desktop viewport. File upload, export downloads, touch layouts, other browser engines and the deployed GitHub Pages URL are outside the acceptance run.

## Next work

1. Extend expression and branch optimization across blocks and compare the byte gains on both self-hosting fixtures.
2. Measure general sequence outlining and private allocation removal on the high-gap pprof and TLA artifacts.
3. Expand the corpus to cover host reference identity and WasmGC heap mutation across exception paths.
