# Third-Party Notices and Licenses (Sam-Hui-dot/moon-wasm-opt)

`Sam-Hui-dot/moon-wasm-opt` itself is licensed under the **Apache License, Version 2.0** (see [`LICENSE`](LICENSE)).

## 1. `moonbitlang/core` & Embedded Standard Library Components

- **Scope**: precompiled MoonBit WebAssembly / WasmGC fixtures (`demo/fixtures/*.wasm`) and compiled browser playground JavaScript bundle (`docs/moon-wasm-opt.js`)
- **Upstream**: https://github.com/moonbitlang/core
- **License**: Apache-2.0 (see [`LICENSE`](LICENSE), [`docs/LICENSE`](docs/LICENSE), and [`demo/fixtures/LICENSE`](demo/fixtures/LICENSE)) plus embedded BSD-3-Clause (Golang, V8), BSD-2-Clause (FreeBSD), MIT (musl / Arm Limited / Rich Felker), and Sun fdlibm components.
- **Verbatim Attribution**: See [`NOTICE`](NOTICE) (also mirrored in [`docs/NOTICE`](docs/NOTICE) and [`demo/fixtures/NOTICE`](demo/fixtures/NOTICE)).

## 2. `moonbitlang/async`

- **Scope**: precompiled CLI WebAssembly fixture (`demo/fixtures/moonbit-self-cli-wasm.wasm`)
- **Upstream**: https://github.com/moonbitlang/async
- **License**: Apache-2.0 (Copyright International Digital Economy Academy; full Apache-2.0 text in [`LICENSE`](LICENSE) and [`demo/fixtures/LICENSE`](demo/fixtures/LICENSE)).

## Optional Verification-Only Assets (Not Redistributed)

The component checks install [`@bytecodealliance/jco@1.44.0`](https://www.npmjs.com/package/@bytecodealliance/jco/v/1.44.0) with `npm ci --ignore-scripts` using [the pinned lockfile](demo/jco/package-lock.json) in the Git-ignored `demo/out/jco/` directory.

The [verification helper](demo/component_runtime.py) downloads four [Bytecode Alliance jco runtime components](https://github.com/bytecodealliance/jco/tree/c9ce440d506442098c0b360d6fec70091e934771/packages/jco-transpile/test/fixtures/components/runtime) (`adder`, `strings`, `lists`, and `resources`) into the Git-ignored `demo/out/upstream/` directory. It checks each component and the [upstream license](https://github.com/bytecodealliance/jco/blob/c9ce440d506442098c0b360d6fec70091e934771/packages/jco-transpile/LICENSE) (Apache-2.0 WITH LLVM-exception) against pinned SHA-256 digests before use.

W25 uses [Wasmtime v52.0.1](https://github.com/bytecodealliance/wasmtime/releases/tag/v52.0.1) and its command adapter (Apache-2.0 WITH LLVM-exception). The local comparison builds [mizchi/wite at 558b6c5](https://github.com/mizchi/wite/tree/558b6c5b3f3dbd4e6500b758d0c04566f8ac6353) (Apache-2.0) outside the repository. Only the WAT guest and host sources, scripts and measurements are supplied here.

W26 adapts two unmodified Preview 1 guests from [wazero](https://github.com/wazero/wazero/tree/403749ff39e0dfbbee107d16f784595c16dfcae2) using Wasmtime's command adapter. The [Go CLI](https://github.com/wazero/wazero/tree/403749ff39e0dfbbee107d16f784595c16dfcae2/examples/cli/testdata) and [Rust cat](https://github.com/wazero/wazero/tree/403749ff39e0dfbbee107d16f784595c16dfcae2/imports/wasi_snapshot_preview1/example/testdata/cargo-wasi) binaries and [Apache-2.0 license](https://github.com/wazero/wazero/blob/403749ff39e0dfbbee107d16f784595c16dfcae2/LICENSE) are SHA-256 checked on download and cache reuse in [the runner](demo/verify_wasi_wasmtime.py). Only the resulting measurements are published.

These temporary verification dependencies and binaries are distributed with neither this repository nor the Mooncakes package.
