# Current coverage and remaining gaps

The working tree uses package version `0.6.1`. Its optimizer, static validator, WAT tools, and size reports are implemented in MoonBit. The CLI and browser workbench use the same core library. Binaryen v133 serves as the independent size and timing reference in the benchmarks. [Benchmark and validation results](../README.md#实测验证结果)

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
- The official spec oracle compares observed returns, traps and link failures. Its runtime limits include unembeddable reference actions and assertions for exhaustion and exception payloads. Browser bundle smoke tests use Node V8 to run the bridge and compare both validators on the four core fixtures.

## Next work

1. Use the cross-project corpus to attribute the remaining `-Oz` byte gap to concrete transformations. Start with larger expression trees, short repeated regions and type-index encodings.
2. Reduce round-to-round rescans after signature and index rewrites. Retain the per-pass byte ledger and compare median wall time on both large self-hosting fixtures.
3. Extend the runtime oracle with exception tag and payload assertions, reference identity across imports, and more WasmGC workloads whose primary behavior is heap mutation.
