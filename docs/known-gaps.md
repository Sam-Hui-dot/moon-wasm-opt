# Current coverage and remaining gaps

The working tree uses package version `0.6.1`. Its optimizer, disassembler and size reports are implemented in MoonBit. The CLI and browser workbench use the same core library. Binaryen v133 serves as the independent size and timing reference in the benchmarks. [Benchmark and validation results](../README.md#实测验证结果)

## Same-host size and timing

The current `-Oz` results for the two large fixtures were measured on the same Windows x64 host with five timed runs per entry. Time includes process startup and I/O.

| Large fixture | MoonBit output B / median ms | Binaryen v133 output B / median ms | Remaining size gap |
|---|---:|---:|---:|
| `moonbit-self-cli-wasm.wasm` | 317,485 / 1482.9 | 287,204 / 809.4 | 30,281 B |
| `moonbit-self-lib-wasmgc.wasm` | 164,618 / 903.3 | 150,256 / 600.1 | 14,362 B |

## Optimization scope

- **Speed preset.** `-O2` uses the encoded cost of an expansion and counts the recoverable body of a single-use internal callee. The speed allowance is limited to stack-only sites. Identical-code folding runs in the first round and the convergence loop can stop after a cleanup round that saves less than 1%. `-Oz` continues while rounds shrink the module, up to the configured limit, then runs similar-function merging and outlining.
- **WasmGC.** The pipeline can remove unused struct fields, tighten some mutable fields, propagate certain immutable integer fields and refine internal non-null parameter types. The analyses retain escaping types, observable identities and validator-required casts. Internal allocation elimination, broader array and field value analysis, and refinement through global control flow remain open.
- **Scalar and control-flow.** Local CSE and CSE v2 reuse bounded expression patterns, sink single-use pure local producers and hoist selected repeated expressions in straight-line regions. Larger expression trees, value numbering across blocks and general multivalue control-flow reshaping remain open.
- **Code layout.** Identity-safe folding, similar-function merging, short trap outlining and frequency-based function-index packing are implemented. Function-index packing keeps imports fixed and leaves modules with opaque custom sections alone. General sequence outlining and broader type and global index packing remain opportunities for size reduction.
- **Constant expressions.** Immutable scalar and static reference globals can be propagated. Heap allocations keep their original identity. More extended constant expressions can be evaluated where the optimizer can preserve traps and identity.

## Validation limits

- The corpus includes the four repository fixtures and six release artifacts from `moon-tla`, `moon-zk` and `moon-pprof`. The sibling WasmGC artifacts expose deterministic library probes. The sibling linear Wasm artifacts exercise their actual CLIs. Each runtime comparison covers the selected inputs and observable results.
- The reference runs use the same Binaryen feature flags for each preset. On both core kernels, Binaryen v133 merges a pair of distinct exported function objects at each measured preset. The numerical results and NaN checks still agree. The corpus records those six cases separately from fully equivalent output.
- The official spec oracle compares observed returns, traps and link failures. Its limits include unsupported assertions and parser edge cases detailed in the README. Browser bundle smoke tests run the browser API under Node V8 on the four core fixtures.

## Next work

1. Use the cross-project corpus to attribute the remaining `-Oz` byte gap to concrete transformations. Start with larger expression trees, short repeated regions and type-index encodings.
2. Reduce round-to-round rescans after signature and index rewrites. Retain the per-pass byte ledger and compare median wall time on both large self-hosting fixtures.
3. Extend the runtime oracle with exception tag and payload assertions, reference identity across imports, and more WasmGC workloads whose primary behavior is heap mutation.
