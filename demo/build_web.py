import base64
import json
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
FIXTURES = ROOT / "demo" / "fixtures"


def main() -> None:
    cmd = ["moon", "build", "--target", "js", "--release", "--deny-warn", "web"]
    print("Running:", " ".join(cmd))
    subprocess.run(cmd, cwd=ROOT, check=True)

    built_js = ROOT / "_build" / "js" / "release" / "build" / "web" / "web.js"
    if not built_js.exists():
        raise FileNotFoundError(f"Expected JS build artifact not found: {built_js}")

    DOCS.mkdir(parents=True, exist_ok=True)
    shutil.copy2(ROOT / "LICENSE", DOCS / "LICENSE")
    shutil.copy2(ROOT / "NOTICE", DOCS / "NOTICE")
    target_js = DOCS / "moon-wasm-opt.js"
    header = (
        "// Sam-Hui-dot/moon-wasm-opt browser bundle — Apache-2.0.\n"
        "// Links portions of moonbitlang/core (Apache-2.0) and embedded third-party components.\n"
        "// Full license text: ./LICENSE | Third-party notices: ./NOTICE\n"
    )
    target_js.write_text(header + built_js.read_text(encoding="utf-8"), encoding="utf-8")
    print(f"Wrote {target_js} ({target_js.stat().st_size} bytes) + docs/LICENSE + docs/NOTICE")

    sample_map = {
        "kernel_wasm": "moonbit-kernel-wasm.wasm",
        "kernel_wasmgc": "moonbit-kernel-wasmgc.wasm",
        "self_lib_wasmgc": "moonbit-self-lib-wasmgc.wasm",
        "self_cli_wasm": "moonbit-self-cli-wasm.wasm",
    }
    # wasm-tools parse + strip --all on GC_NESTED in verify_component.py.
    # Keep the offline workbench build independent of the oracle toolchain.
    encoded = {"component": (
        "AGFzbQ0AAQAEngEAYXNtDQABAAFeAGFzbQEAAAABFgRfAn8AfwBgAWQAAX9gAX8Bf2AAAX8DBAMBAgMHCwEH"
        "Y29tcHV0ZQABCikDDwAgAPsCAAAgAPsCAAFqCxEAIABBBkEHbPsAABAAQQBqCwUAQeEACwIEAQAAAAcIAUAB"
        "AXh6AHoGDQEAAAEAB2NvbXB1dGUIBgEAAAAAAAsNAQAHY29tcHV0ZQEAAAUEAQAAAAYMAQEAAAdjb21wdXRl"
        "Cw0BAAdjb21wdXRlAQAA"
    )}
    for key, fname in sample_map.items():
        path = FIXTURES / fname
        encoded[key] = base64.b64encode(path.read_bytes()).decode("ascii")

    samples_js = DOCS / "samples.js"
    samples_js.write_text(
        "globalThis.MOON_WASM_OPT_SAMPLES = " + json.dumps(encoded) + ";\n",
        encoding="utf-8",
    )
    print(f"Wrote {samples_js} ({samples_js.stat().st_size} bytes)")

    smoke = (
        "require('./docs/moon-wasm-opt.js');\n"
        "require('./docs/samples.js');\n"
        "const S = globalThis.MOON_WASM_OPT_SAMPLES;\n"
        "const M = globalThis.MoonWasmOpt;\n"
        "for (const [k, b64] of Object.entries(S)) {\n"
        "  const original = M.validateWasm(b64);\n"
        "  if (!original.ok) throw new Error('input validation failed for ' + k + ': ' + original.error);\n"
        "  const res = M.optimizeWasm(b64, { preset: 'Oz', converge: true });\n"
        "  if (!res.ok) throw new Error('optimize failed for ' + k + ': ' + res.error);\n"
        "  const optimized = M.validateWasm(res.optimized_b64);\n"
        "  if (!optimized.ok) throw new Error('output validation failed for ' + k + ': ' + optimized.error);\n"
        "  const bytes = Buffer.from(res.optimized_b64, 'base64');\n"
        "  if (k === 'component') {\n"
        "    const a = M.inspectWasm(b64), b = M.inspectWasm(res.optimized_b64);\n"
        "    const core = b.report.children[0].core_modules[0];\n"
        "    const detail = res.report.children[0].core_modules[0];\n"
        "    const raw = bytes.subarray(core.offset, core.offset + core.bytes);\n"
        "    const api = new WebAssembly.Instance(new WebAssembly.Module(raw)).exports;\n"
        "    if (a.wit !== b.wit || res.kind !== 'component' || api.compute(7) !== 49 ||\n"
        "        res.report.saved_bytes <= 0 || detail.before_bytes <= detail.after_bytes ||\n"
        "        core.bytes !== detail.after_bytes || !res.markdown.includes('WasmGC'))\n"
        "      throw new Error('component optimization failed');\n"
        "    console.log('WEB_SMOKE_OK', k, a.report.total_bytes, '->', bytes.length);\n"
        "    continue;\n"
        "  }\n"
        "  if (!WebAssembly.validate(bytes)) throw new Error('WebAssembly.validate failed for ' + k);\n"
        "  if (res.report.saved_bytes <= 0) throw new Error('expected positive savings for ' + k);\n"
        "  console.log('WEB_SMOKE_OK', k, res.report.before_bytes, '->', res.report.after_bytes, 'saved=' + res.report.saved_pct + '%', 'funcs=' + res.report.before_funcs + '->' + res.report.after_funcs);\n"
        "}\n"
        "const assembled = M.assembleWat('(module (func (export \"answer\") (result i32) (i32.const 42)))');\n"
        "if (!assembled.ok) throw new Error(assembled.error);\n"
        "const printed = M.printWasm(assembled.wasm_b64);\n"
        "const back = printed.ok && M.assembleWat(printed.wat);\n"
        "if (!back.ok) throw new Error('WAT round-trip failed');\n"
        "const instance = new WebAssembly.Instance(new WebAssembly.Module(Buffer.from(back.wasm_b64, 'base64')));\n"
        "if (instance.exports.answer() !== 42) throw new Error('WAT output changed behavior');\n"
        "const malformedWat = M.assembleWat('(module \\n (func bad))');\n"
        "if (malformedWat.ok || malformedWat.line !== 2 || !malformedWat.column) throw new Error('missing WAT location');\n"
        "const invalid = M.validateWasm('AGFzbQ==');\n"
        "if (invalid.ok || !invalid.error) throw new Error('missing malformed binary diagnostic');\n"
    )
    subprocess.run(["node", "-e", smoke], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
