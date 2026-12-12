"""Opt-in moon-cel and MoonLean comparison. Network access requires --download."""

import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile
from pathlib import Path
from urllib.request import urlopen

from corpus_utils import check_report, require_v133, write_report
from verify_oracle import OUT, ROOT, binaryen_feature_flags

REVISION = "ad0ad20885de2b2e2c351ecff97c8f2db1b52bc5"
CEL_BASE = f"https://raw.githubusercontent.com/XinOrigin/moon-cel/{REVISION}/docs"
LEAN_URL = "https://lukehoban.com/moonlean/leankernel/playground.wasm"
SHA256 = {
    "moon_cel_arena_gc.wasm": "28b8b2651b598348bb16684a0ab379f7fa9cdd3b590d099251379eb60536b196",
    "moon_cel_arena_wasm.wasm": "d5f22a804a58d3ea88cd5f39644fffc0006cf49dc1f314034220f27829256935",
    "playground.wasm": "4bf3637789645a5359c128c49eabedf6960697e059501ce3d21d5adc9b0f7422",
}
URLS = {name: LEAN_URL if name == "playground.wasm" else f"{CEL_BASE}/{name}" for name in SHA256}
DEFAULT_DIR = OUT / "w11-external"

# The upstream arena exercises five CEL workloads. The second probe compiles
# a new expression, reuses its handle with two inputs and compares the full
# observable response, including evaluation cost and step count.
HEADER = r"""
const assert = require("node:assert/strict");
const bytes = require("node:fs").readFileSync(process.argv[1]);
function report(mod, result) {
  const api = WebAssembly.Module.exports(mod).map(x => [x.name, x.kind]).sort();
  console.log(JSON.stringify({api, result}));
}
"""
CEL = HEADER + r"""
const mod = new WebAssembly.Module(bytes);
assert.deepEqual(WebAssembly.Module.imports(mod), []);
const e = new WebAssembly.Instance(mod).exports;
const arena = [0, 1, 2, 3, 4].map(i => e.arena_run(i, 5));
assert.deepEqual(arena, [-2036381051, -1073953780, 870555705, -1937312, -266674641]);
function send(text) {
  const bytes = Buffer.from(text);
  assert.equal(e.in_begin(bytes.length), bytes.length);
  for (const [i, b] of bytes.entries()) assert.equal(e.in_push_byte(b), i + 1);
}
send('order.count > 2 && order.tag == "\u8336"');
const handle = e.cel_compile_handle();
assert.ok(handle >= 0);
const answers = [1, 5].map(count => {
  send(JSON.stringify({ctx: {order: {count, tag: "\u8336"}}, unknowns: []}));
  e.cel_eval_handle(handle, 100000);
  const size = e.out_len();
  assert.ok(size > 0 && size < 4096);
  const result = JSON.parse(Buffer.from(Array.from({length: size}, (_, i) => e.out_byte(i))).toString());
  assert.equal(result.ok, true);
  assert.equal(result.value_json, count > 2);
  return result;
});
assert.equal(e.cel_free_handle(handle), 1);
report(mod, {arena, answers});
"""

LEAN = HEADER + r"""
const mod = new WebAssembly.Module(bytes, {builtins: ["js-string"], importedStringConstants: "_"});
assert.deepEqual(WebAssembly.Module.imports(mod), []);
const pg = new WebAssembly.Instance(mod).exports;
pg.reset(360);
const good = JSON.parse(pg.run("axiom Bird : Prop\naxiom owl : Bird\ntheorem night : Bird := owl\n#print axioms night"));
assert.deepEqual(good.map(r => r.status), ["ok", "ok", "ok", "ok"]);
assert.match(good[3].out, /depends on axioms: \[owl, Bird\]/);
const bad = JSON.parse(pg.run("axiom Bird : Prop\ntheorem wrong : Bird := Prop"));
assert.deepEqual(bad.map(r => r.status), ["ok", "error"]);
assert.match(bad[1].out, /expected to have type/);
const unknown = JSON.parse(pg.run("#check absent"));
assert.equal(unknown[0].status, "error");
assert.match(unknown[0].out, /unknown identifier/);
report(mod, {good, bad, unknown});
"""


def fetch_inputs(folder, download):
    sources = []
    for name, expected in SHA256.items():
        path = folder / name
        if path.is_file():
            data = path.read_bytes()
        elif download:
            with urlopen(URLS[name], timeout=60) as response:
                data = response.read(1_000_000)
        else:
            raise FileNotFoundError(f"Missing {path}. Supply --download or stage all inputs.")
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError(f"SHA-256 mismatch for {path}")
        if not path.exists():
            folder.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as dest:
                dest.write(data)
        sources.append(path)
    return sources


def run(*command):
    result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8", timeout=180)
    if result.returncode:
        raise RuntimeError(f"{command[0]} failed for {command[-1]}:\n{result.stdout}\n{result.stderr}")
    return result.stdout.strip()


def verify(cli, path, probe):
    run(cli, "validate", path)
    run("wasm-tools", "validate", path)
    return json.loads(run("node", "-e", probe, "--", path))


def breakdown(cli, path):
    info = json.loads(run(cli, "inspect", path, "--format", "json"))
    sizes = {s["name"]: s["bytes"] for s in info["sections"]}
    return {"code_bytes": sizes["code"], "data_bytes": sizes.get("data", 0),
            "functions": info["defined_func_count"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, help="Override native release moon-wasm-opt executable")
    parser.add_argument("--inputs", type=Path, default=DEFAULT_DIR)
    parser.add_argument("--download", action="store_true", help="Fetch missing inputs and require pinned hashes")
    parser.add_argument("--out", type=Path, default=DEFAULT_DIR / "results.json")
    args = parser.parse_args()
    check_report(parser, args.out)
    cli = args.cli.resolve() if args.cli else shutil.which(
        "main", path=str(ROOT / "_build/native/release/build/cmd/main")
    )
    binaryen = shutil.which("wasm-opt")
    if not cli or not Path(cli).is_file() or not all([binaryen, shutil.which("node"), shutil.which("wasm-tools")]):
        parser.error("Build native release cmd/main and put Node, wasm-opt and wasm-tools on PATH")
    version = run(binaryen, "--version")
    require_v133(parser, version)
    inputs = fetch_inputs(args.inputs, args.download)
    flags = binaryen_feature_flags(binaryen)
    rows = []
    report = {
        "sources": URLS, "sha256": SHA256,
        "node": run("node", "--version"), "wasm_tools": run("wasm-tools", "--version"),
        "binaryen": version, "binaryen_flags": flags,
        "cli_sha256": hashlib.sha256(Path(cli).read_bytes()).hexdigest(), "rows": rows,
    }
    with tempfile.TemporaryDirectory(prefix="external-") as tmp:
        for source in inputs:
            probe = LEAN if source.name == "playground.wasm" else CEL
            before = verify(cli, source, probe)
            for preset in ("-O1", "-O2", "-Oz"):
                row = {"input": source.name, "preset": preset, "original_bytes": source.stat().st_size}
                for tool, command in (
                    ("moon", [cli, "opt", source, preset, "--out"]),
                    ("binaryen", [binaryen, preset, *flags, source, "-o"]),
                ):
                    dest = Path(tmp) / f"{source.stem}-{tool}{preset}.wasm"
                    run(*command, dest)
                    if verify(cli, dest, probe) != before:
                        raise RuntimeError(f"Runtime mismatch for {dest.name}")
                    row[f"{tool}_bytes"] = dest.stat().st_size
                    if preset == "-Oz":
                        row[f"{tool}_detail"] = breakdown(cli, dest)
                rows.append(row)
                print(json.dumps(row), flush=True)
    write_report(args.out, report)


if __name__ == "__main__":
    main()
