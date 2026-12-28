"""Opt-in application comparison with an optional W17 community extension. Network access requires --download."""

import argparse
import hashlib
import io
import json
import time
import statistics
import zipfile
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
# Pinned source archives and independently pinned release binaries. The
# package path is also the only build target executed in each source tree.
BUILDS = {
    "recalc.wasm": ("shine-gengar/cutoff", "a075780a54f15923e85396597aab75f2c1c031df",
                    "5add7f4f612396c9592a107dc8373f516b6456c0a3f3fb8b72cae0ed6afee5af",
                    "wasm-gc", "examples/recalc", "examples/recalc/recalc.wasm"),
    "moonjls.wasm": ("SUNhuixin-2007/MoonJLS", "8bc9e747cccb3aaebd0026f54f42953727883225",
                     "5d6d564c7acdf2308bd610aa6adcbd6bcde7928ca0009d09dee4f994023281f6",
                     "wasm-gc", "cmd/demo", "cmd/demo/demo.wasm"),
    "engine.wasm": ("asdshuaishuai/a3dfm", "0f2948793f56a16239d8689b77dd8ccbfd12018a",
                    "c8235b3a4a371d88683262ab0f9eacf2b0cc31611a23ebefcc2f419a5670afae",
                    "wasm", "packages/wasm", "packages/wasm/wasm.wasm"),
    "web.wasm": ("buguoshixc/mooncalc", "1268f19e81bb46eaad68ccdf5481ce44e0d76c0f",
                 "e402a304f919a02c22babc67c14d6e286a132c9acc0653ec0f87c0d7027a0d08",
                 "wasm-gc", "web", "buguoshixc/mooncalc/web/web.wasm"),
    "browser.wasm": ("0717lee/moonflac", "67495e6607ae1354232978d34cca3234a5b9ef6a",
                     "b07a5e8385e0b7293f3f45ece73532b84a5bbf659b68755407138296805e9351",
                     "wasm-gc", "browser", "browser/browser.wasm"),
}
URLS.update({name: f"https://codeload.github.com/{repo}/zip/{rev}"
             for name, (repo, rev, *_) in BUILDS.items()})
SHA256.update({
    "engine.wasm": "dee8e51ca9cd49c499cd8bf82e3a6c2b22b1440386da2955d5d5a3877eccc522",
    "web.wasm": "d90ab2c28be51a3abfe5f730e9229932f48991e3617509ebf43e99c67cd3a529",
    "browser.wasm": "84a5994aea8c4e9a4d245d031c1855f2e72813a2bcb40595618372fab4b44202",
})

COMMUNITY = {
    "recalc.wasm": "8a8b819f9d250ddd76c20b8645e10c09510f869eb201ed0cb7d4ceffbca42916",
    "moonjls.wasm": "0a52ef136f7526769b0cf54e40981fdd7649fcdaa75d2bf32c9251b884880e61",
}

NOTICE = r"""
import {readFileSync,writeFileSync} from "node:fs";
import {noticeLines,withLicenseSection} from "./scripts/dev/copy-wasm.mjs";
import {coreLibrary,readCore,repository} from "./scripts/dev/licenses.mjs";
const core = readCore(coreLibrary());
if (core.unexpected.length) throw Error("unknown core headers");
const lines = noticeLines(core,{url: repository + "/tree/" + process.argv[1]});
const raw = readFileSync(process.argv[2]);
const data = withLicenseSection(raw, lines.join("\n")+"\n");
writeFileSync(process.argv[3],data);
"""


def build_input(name, data):
    repo, rev, digest, target, package, output = BUILDS[name]
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"archive SHA-256 mismatch for {repo}")
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            if archive.comment != rev.encode():
                raise ValueError(f"unexpected revision for {repo}")
            archive.extractall(tmp)
        root = Path(tmp) / f"{repo.split('/')[1]}-{rev}"
        run("moon", "build", "--target", target, "--release", package, cwd=root)
        raw = root / "_build" / target / "release/build" / output
        if name == "engine.wasm":
            run("node", "--input-type=module", "-e", NOTICE, "--", rev, raw, name, cwd=root)
            return (root / name).read_bytes()
        return raw.read_bytes()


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


A3DFM = HEADER + r"""
const mod = new WebAssembly.Module(bytes);
const e = new WebAssembly.Instance(mod, {agentfield: {metric() {}}}).exports;
function apply(cmd) {
  new Uint8Array(e.memory.buffer, 524288, cmd.length).set(cmd);
  return e.apply(cmd.length);
}
function snapshot() {
  assert.equal(e.canonical_digest(), 128);
  return Buffer.from(e.memory.buffer, e.canonical_address(), 128).toString("hex");
}
const reset = apply([1,11,0,0,0]);
const before = snapshot();
const orb = Buffer.alloc(53);
orb.set([2,1]);
for (const at of [26,30,34]) orb.writeInt32LE(65536, at);
orb.fill(255,50);
const spawned = apply(orb);
const after = snapshot();
assert.notEqual(before,after);
const queries = [e.query(384,240),e.query(700,20),e.query(0,0)];
assert.deepEqual([reset,spawned,...queries], [0,1,1,0,0]);
const notices = WebAssembly.Module.customSections(mod, "license");
if (process.argv[2] !== "--report-notice") assert.equal(notices.length, 1);
const license = notices.length === 1 ?
  require("node:crypto").createHash("sha256").update(Buffer.from(notices[0])).digest("hex") : null;
report(mod, {license,reset,spawned,before,after,queries});
"""

CALC = HEADER + r"""
const mod = new WebAssembly.Module(bytes, {builtins:["js-string"], importedStringConstants:"_"});
assert.deepEqual(WebAssembly.Module.imports(mod), []);
const e = new WebAssembly.Instance(mod).exports;
function call(fn, input) {
  const result = JSON.parse(fn(JSON.stringify(input)));
  assert.equal(result.ok, true);
  return result;
}
const value = call(e.evaluate_json, {grid:{A1:3,A2:5},formula:"=SUM(A1:A2)*2"});
const error = call(e.evaluate_json, {grid:{B1:{formula:"=1/0"}},formula:"=B1+3"});
assert.equal(value.results[0].value.value, 16);
assert.equal(error.results[0].value.value, "#DIV/0!");
const grid = {A1:1,B1:{formula:"=A1*2"},C1:{formula:"=B1+1"},E1:{formula:"=7*7"}};
const first = call(e.recalc_incremental_json, {grid,reset:true});
grid.A1 = 5;
const edit = call(e.recalc_incremental_json, {grid,changed:["A1"]});
assert.equal(first.incremental.full, true);
assert.equal(edit.incremental.full, false);
assert.deepEqual(edit.incremental.recomputed, ["B1","C1"]);
assert.deepEqual(edit.results, call(e.evaluate_json, {grid}).results);
report(mod, {value,error,first,edit});
"""

FLAC = HEADER + r"""
const mod = new WebAssembly.Module(bytes);
// One stereo frame of synthetic signed 16-bit PCM, encoded with FFmpeg.
// The two generators below are independent of the decoder.
const frame = Buffer.from("ZkxhQ4AAACIAIAAgAAAAAACcA+gC8AAAAAAAAAAAAAAAAAAAAAAAAAAA//hlGAAfCkU4MMVuSrmKNq47imUFDJUi6un/dYyxxcNOvkSZYwaOHxETFRgaI35cfvn/lwA08/C+QRWJwzTQCfTKMYPAk70TJgqy50SdRyybDJUNqXVT6ZRjB4EneiZMFWXOiTqA3Hk=", "base64");
function decode(input) {
  const result = {pcm:[], messages:[]};
  let kind, buf;
  const moonflac = {
    input_length: () => input.length, input_byte: i => input[i],
    begin(rate,channels,bits,length) {
      result.format = [rate,channels,bits,length];
      result.pcm = Array.from({length:channels}, () => []);
    },
    layout(mask,explicit) { result.layout = [mask,explicit]; },
    pcm_sample(ch,i,v) { assert.equal(i, result.pcm[ch].length); result.pcm[ch].push(v); },
    bytes_begin(k,n) { kind=k; buf=Buffer.alloc(n); },
    bytes_put(i,b) { buf[i]=b; },
    bytes_end() { result.messages.push([kind,buf.toString()]); }
  };
  new WebAssembly.Instance(mod, {moonflac}).exports.run_decode();
  return result;
}
const full = decode(frame);
assert.deepEqual(full.format, [16000,2,16,32]);
assert.deepEqual(full.pcm[0], Array.from({length:32}, (_,i) => i*1000-16000));
assert.deepEqual(full.pcm[1], Array.from({length:32}, (_,i) => ((i*37)%17-8)*105));
const short = decode(frame.subarray(0,-3));
assert.deepEqual(short.pcm, []);
assert.equal(short.messages[0][0], 2);
assert.match(short.messages[0][1], /truncated FLAC stream/);
report(mod, {full,short});
"""


CONSOLE = HEADER + r"""
const mod = new WebAssembly.Module(bytes);
let stdout = "";
const host = {spectest: {print_char(c) { stdout += String.fromCodePoint(c); }}};
new WebAssembly.Instance(mod, host).exports._start();
"""

RECALC = CONSOLE + r"""
assert.match(stdout, /\b1251\b[\s\S]*after B2 = 40[\s\S]*\b10215\b/);
assert.match(stdout, /visited=4  recomputed=2  skipped=2  changed=1/);
assert.equal(stdout.match(/#CYCLE!/g)?.length, 3);
assert.ok(stdout.includes("SUM(A1:B1) = 30"));
report(mod, stdout);
"""

MOONJLS = CONSOLE + r"""
assert.ok(stdout.includes("lossless bytes: 272, exact pixels: true"));
assert.ok(stdout.includes("NEAR=3 bytes: 154, maximum absolute sample error: 3"));
report(mod, stdout);
"""


def fetch_inputs(folder, download, community=False):
    sources = []
    for name, expected in (SHA256 | COMMUNITY if community else SHA256).items():
        path = folder / name
        if path.is_file():
            data = path.read_bytes()
        elif download:
            with urlopen(URLS[name], timeout=60) as response:
                data = response.read(8_000_000)
            if name in BUILDS:
                data = build_input(name, data)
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


def run(*command, cwd=None):
    result = subprocess.run(command, cwd=cwd, capture_output=True, text=True, encoding="utf-8", timeout=180)
    if result.returncode:
        raise RuntimeError(f"{command[0]} failed for {command[-1]}:\n{result.stdout}\n{result.stderr}")
    return result.stdout.strip()


def verify(cli, path, probe):
    run(cli, "validate", path)
    run("wasm-tools", "validate", path)
    return json.loads(run("node", "-e", probe, "--", path))


def breakdown(cli, path):
    info = json.loads(run(cli, "inspect", path, "--format", "json"))
    sizes = {}
    for section in info["sections"]:
        key = section["name"]
        sizes[key] = sizes.get(key, 0) + section["bytes"]
    total = path.stat().st_size
    if sum(sizes.values()) + 8 != total:
        raise ValueError(f"section accounting mismatch: {path}")
    custom = sum(v for k, v in sizes.items() if k.startswith("custom:"))
    return {"sections": sizes, "bytes": total, "custom_bytes": custom,
            "core_bytes": total - custom, "functions": info["defined_func_count"]}


def probe_for(source):
    return {"playground.wasm": LEAN, "engine.wasm": A3DFM, "web.wasm": CALC,
            "browser.wasm": FLAC, "recalc.wasm": RECALC, "moonjls.wasm": MOONJLS}.get(source.name, CEL)


def compare(cli, baseline, binaryen, flags, source, tmp, repeat):
    probe = probe_for(source)
    before = verify(cli, source, probe)
    original = breakdown(cli, source)
    keep = ["--keep-custom"] if source.name == "engine.wasm" else []
    rows = []
    for preset in ("-O1", "-O2", "-Oz"):
        commands = {"moon": [cli, "opt", source, preset, *keep, "--out"],
                    "binaryen": [binaryen, preset, *flags, source, "-o"]}
        if baseline:
            commands["baseline"] = [baseline, "opt", source, preset, *keep, "--out"]
        row = {"input": source.name, "preset": preset, "original_bytes": original["bytes"]}
        names = list(commands)
        samples = {key: [] for key in names}
        hashes = {}
        for i in range(repeat + 1):
            offset = i % len(names)
            for key in names[offset:] + names[:offset]:
                dest = tmp / f"{source.stem}-{key}{preset}.wasm"
                dest.unlink(missing_ok=True)
                start = time.perf_counter()
                run(*commands[key], dest)
                elapsed = (time.perf_counter() - start) * 1000
                digest = hashlib.sha256(dest.read_bytes()).hexdigest()
                if hashes.setdefault(key, digest) != digest:
                    raise RuntimeError(f"unstable output for {dest.name}")
                if i:
                    samples[key].append(elapsed)
                    continue
                if verify(cli, dest, probe) != before:
                    raise RuntimeError(f"runtime mismatch for {dest.name}")
                detail = breakdown(cli, dest)
                row[f"{key}_bytes"] = detail["bytes"]
                row[f"{key}_detail"] = detail
        for key in names:
            row[key + "_ms"] = statistics.median(samples[key])
        row.update(samples_ms=samples, sha256=hashes, validated=names, matched=names)
        for field in ("bytes", "core_bytes"):
            row["delta_" + field] = row["moon_detail"][field] - row["binaryen_detail"][field]
        rows.append(row)
        print(source.name, preset, row["moon_bytes"], row["binaryen_bytes"],
              "core delta", row["delta_core_bytes"], flush=True)
    return {"original": original, "probe": before}, rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, help="Override native release moon-wasm-opt executable")
    parser.add_argument("--inputs", type=Path, default=DEFAULT_DIR)
    parser.add_argument("--download", action="store_true", help="Fetch missing inputs and require pinned hashes")
    parser.add_argument("--out", type=Path, default=OUT / "w12-external.json")
    parser.add_argument("--wasm-tools-version", choices=("1.264.0", "1.227.1"), default="1.264.0")
    parser.add_argument("--community", action="store_true", help="Include cutoff and MoonJLS in addition to the original six")
    parser.add_argument("--baseline-cli", type=Path)
    parser.add_argument("--repeat", type=int, default=3)
    args = parser.parse_args()
    if args.repeat < 1:
        parser.error("repeat must be positive")
    check_report(parser, args.out)
    cli = args.cli.resolve() if args.cli else shutil.which(
        "main", path=str(ROOT / "_build/native/release/build/cmd/main")
    )
    binaryen = shutil.which("wasm-opt")
    if not cli or not Path(cli).is_file() or not all([binaryen, shutil.which("node"), shutil.which("wasm-tools")]):
        parser.error("Build native release cmd/main and put Node, wasm-opt and wasm-tools on PATH")
    version = run(binaryen, "--version")
    require_v133(parser, version)
    tools = run("wasm-tools", "--version")
    if tools.split()[:2] != ["wasm-tools", args.wasm_tools_version]:
        parser.error(f"expected wasm-tools {args.wasm_tools_version}, found {tools}")
    if args.baseline_cli and not args.baseline_cli.is_file():
        parser.error("missing baseline CLI")
    inputs = fetch_inputs(args.inputs, args.download, args.community)
    flags = binaryen_feature_flags(binaryen)
    rows = []
    report = {
        "sources": {p.name: URLS[p.name] for p in inputs}, "sha256": SHA256 | COMMUNITY if args.community else SHA256,
        "node": run("node", "--version"), "wasm_tools": tools,
        "builds": {p.name: BUILDS[p.name] for p in inputs if p.name in BUILDS}, "inputs": {}, "repeat": args.repeat, "warmups": 1,
        "keep_custom": ["engine.wasm"], "validators": ["moon", "wasm-tools", "V8"],
        "binaryen": version, "binaryen_flags": flags,
        "cli_sha256": hashlib.sha256(Path(cli).read_bytes()).hexdigest(), "rows": rows,
    }
    if args.baseline_cli:
        report["baseline_sha256"] = hashlib.sha256(args.baseline_cli.read_bytes()).hexdigest()
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="external-", dir=OUT) as tmp:
        for source in inputs:
            detail, results = compare(cli, args.baseline_cli, binaryen, flags, source, Path(tmp), args.repeat)
            report["inputs"][source.name] = detail
            rows.extend(results)
    write_report(args.out, report)


if __name__ == "__main__":
    main()
