"""Offline smoke test once the CLI's MoonBit dependencies are available."""

import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CLI = ["moonrun", "_build/wasm/release/build/cmd/main/main.wasm", "--"]
V8 = """
const fs = require('node:fs'), assert = require('node:assert/strict');
const calls = process.argv.slice(1).map(path => {
  const bytes = fs.readFileSync(path);
  assert.ok(WebAssembly.validate(bytes), path);
  const {fib} = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
  return [0, 1, 10, 25].map(n => fib(n));
});
assert.deepEqual(calls[0], [0, 1, 55, 75025]);
assert.deepEqual(calls[1], calls[0]);
"""


def run(*args):
    result = subprocess.run(args, cwd=ROOT, capture_output=True, encoding="utf-8", errors="replace")
    if result.returncode:
        raise RuntimeError(f"{args[0]} exited {result.returncode}\n{result.stdout}{result.stderr}")
    return result.stdout


def main():
    start = time.perf_counter()
    for tool in ("moon", "moonrun", "node"):
        if not shutil.which(tool):
            raise RuntimeError(f"{tool} is required on PATH (MoonBit toolchain and Node.js 24)")
    run("moon", "check", "--target", "wasm", "--deny-warn")
    run("moon", "build", "--target", "wasm", "--release", "--deny-warn", "cmd/main")
    print("PASS  MoonBit core check and Wasm CLI build", flush=True)
    hashes = json.loads((ROOT / "demo/w10-inputs.json").read_text(encoding="utf-8"))["inputs"]
    with tempfile.TemporaryDirectory(prefix="moon-quick-") as tmp:
        for backend in ("wasm", "wasmgc"):
            src = ROOT / f"demo/fixtures/moonbit-kernel-{backend}.wasm"
            if hashlib.sha256(src.read_bytes()).hexdigest() != hashes[src.name]:
                raise ValueError(f"fixture SHA-256 mismatch: {src.name}")
            report = json.loads(run(*CLI, "verify-equiv", src, "--func", "fib",
                                    "--args", '[{"type":"i32","value":"10"}]'))
            checks = report["checks"]
            if (not report["ok"] or [c["preset"] for c in checks] != ["-O1", "-O2", "-Oz"]
                    or not all(c["ok"] and c["after"] == report["before"] for c in checks)
                    or report["before"][0]["results"] != [{"type": "i32", "value": "55"}]):
                raise ValueError(f"verify-equiv failed: {report}")
            dst = Path(tmp) / src.name
            run(*CLI, "opt", src, "-Oz", "--out", dst)
            run(*CLI, "validate", dst)
            run("node", "-e", V8, "--", src, dst)
            before, after = src.stat().st_size, dst.stat().st_size
            if not 0 < after < before or after != checks[-1]["after_bytes"]:
                raise ValueError(f"unexpected -Oz size: {after}")
            print(f"PASS  {src.name}  verify-equiv 3/3  -Oz {before} -> {after} B  "
                  "MoonBit + V8  fib 4/4", flush=True)
    print(f"PASS  2 pinned kernels in {time.perf_counter() - start:.2f} s")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, IndexError) as error:
        sys.exit(f"FAIL  {error}")
