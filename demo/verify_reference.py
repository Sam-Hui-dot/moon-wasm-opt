"""Run the WebAssembly/spec reference interpreter on saved component cores."""

import argparse
import json
from pathlib import Path
import tempfile

from component_fixtures import map_cores
from component_runtime import digest
from verify_interp import PIN
from verify_oracle import run
from verify_wasi_wasmtime import CASES, LEGACY, VARIANTS


def verify(interpreter, directory):
    version = run([interpreter, "-v", "-e", ""]).stdout.strip()
    if version != "wasm 3.0.0 reference interpreter":
        raise ValueError(version)
    results = {}
    for name in [*CASES, LEGACY, "linear"]:
        rows = results[name] = {}
        for variant in VARIANTS:
            key = "original" if name == "linear" and variant == "baseline" else variant
            source = directory / f"{name}-{key}.wasm"
            cores = []

            def validate(raw):
                with tempfile.TemporaryDirectory() as tmp:
                    path = Path(tmp) / "core.wasm"
                    path.write_bytes(raw)
                    if name == "linear" and not cores:
                        checks = " ".join(
                            f'(assert_return (invoke "fib" (i32.const {n})) (i32.const {expected}))'
                            for n, expected in [(0, 0), (1, 1), (10, 55), (15, 610)])
                        # Binary input defines a module in spec 3.0. Instantiate before invoking.
                        run([interpreter, path, "-e", "(module instance) " + checks])
                    else:
                        # No Component Model host here. Check imported modules without linking.
                        run([interpreter, "-d", path])
                    cores.append(digest(path))
                return raw

            map_cores(source.read_bytes(), validate)
            rows[key] = {"sha256": digest(source), "cores": cores}
        print(name, len(rows), "OK", flush=True)
    return {"version": version, "interpreter_sha256": digest(interpreter), "spec_rev": PIN,
            "results": results}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spec", type=Path)
    parser.add_argument("interpreter", type=Path)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if run(["git", "-C", args.spec, "rev-parse", "HEAD"]).stdout.strip() != PIN:
        parser.error(f"expected WebAssembly/spec at {PIN}")
    report = verify(args.interpreter.resolve(), args.directory)
    args.out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
