"""Compare validators and execution on deterministic MoonBit-generated Wasm."""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

from verify_oracle import OUT, ROOT, find_cli_cmd

PROFILES = ("core", "multivalue", "gc", "simd")
PRESETS = ("-O1", "-O2", "-Os", "-Oz")
BATCH_SIZE = 50

NODE_HARNESS = r"""
const fs = require("node:fs");

function load(path) {
  const bytes = fs.readFileSync(path);
  if (!WebAssembly.validate(bytes)) {
    new WebAssembly.Module(bytes); // Surface the validation error from V8.
    throw new Error("WebAssembly.validate returned false");
  }
  return new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports.run;
}

function observe(run, input) {
  try {
    return { kind: "returns", value: run(input) };
  } catch (error) {
    if (!(error instanceof WebAssembly.RuntimeError)) throw error;
    return { kind: "traps", value: error.message };
  }
}

function equal(left, right) {
  if (Array.isArray(left)) {
    return Array.isArray(right) && left.length === right.length &&
      left.every((item, i) => Object.is(item, right[i]));
  }
  return Object.is(left, right);
}

function describe(value) {
  if (Array.isArray(value)) return "[" + value.map(describe).join(", ") + "]";
  if (Object.is(value, -0)) return "-0";
  if (typeof value === "bigint") return String(value) + "n";
  return String(value);
}

function assertSame(expected, actual, input) {
  if (expected.kind !== actual.kind || !equal(expected.value, actual.value)) {
    throw new Error("run(" + input + "): expected " + expected.kind + " " +
      describe(expected.value) + ", got " + actual.kind + " " + describe(actual.value));
  }
}

function verify(row) {
  const inputs = [0, 1, 2, 3, 4, 5, 6, 7, 8, -1, -8, 0x7fffffff, -0x80000000,
    Number(BigInt.asIntN(32, BigInt(row.seed))), 1, 0];
  const baseline = load(row.original);
  const first = new Map();
  const expected = inputs.map(input => {
    const actual = observe(baseline, input);
    if (first.has(input)) assertSame(first.get(input), actual, input);
    first.set(input, actual);
    return actual;
  });
  const traps = expected.filter(result => result.kind === "traps").length;
  const counts = { returns: inputs.length - traps, traps };
  const variants = {};
  for (const [label, path] of Object.entries(row.variants)) {
    try {
      const candidate = load(path);
      for (const [i, input] of inputs.entries()) {
        assertSame(expected[i], observe(candidate, input), input);
      }
      variants[label] = counts;
    } catch (error) {
      throw new Error(label + ": " + error.message);
    }
  }
  return { baseline: counts, variants };
}

const verified = [];
for (const row of JSON.parse(fs.readFileSync(0, "utf8"))) {
  try {
    verified.push(verify(row));
  } catch (error) {
    console.log(JSON.stringify({verified, failure: {seed: row.seed, reason: error.message}}));
    process.exitCode = 1;
    break;
  }
}
if (!process.exitCode) console.log(JSON.stringify({verified}));
"""


def run(command):
    return subprocess.run(
        command, cwd=ROOT, capture_output=True, encoding="utf-8",
        errors="replace", timeout=75,
    )


def diagnostic(result):
    return f"exit {result.returncode}: {(result.stdout + result.stderr).strip()}"


def check(command, label):
    result = run(command)
    if result.returncode:
        raise RuntimeError(f"{label}: {diagnostic(result)}")
    return result.stdout.strip()


def validate(cli, tool, path, label):
    moon = run([*cli, "validate", str(path)])
    wasm_tools = run([tool, "validate", str(path)])
    if moon.returncode or wasm_tools.returncode:
        raise RuntimeError(
            f"{label}: MoonBit {diagnostic(moon)}; wasm-tools {diagnostic(wasm_tools)}"
        )


def prepare(cli, tool, directory, seed, wat):
    original = str(directory / f"{seed}.wasm")
    validate(cli, tool, original, "input validation")
    variants = {}
    for preset in PRESETS:
        output = str(directory / f"{seed}{preset}.wasm")
        check([*cli, "opt", original, preset, "--out", output], preset)
        validate(cli, tool, output, f"{preset} validation")
        variants[preset] = output
    if wat:
        text = str(directory / f"{seed}.wat")
        output = str(directory / f"{seed}-wat.wasm")
        check([*cli, "print", original, "--out", text], "WAT print")
        check([*cli, "parse", text, "--out", output, "--validate"], "WAT parse")
        validate(cli, tool, output, "WAT round-trip validation")
        variants["wat"] = output
    return {"seed": str(seed), "original": original, "variants": variants}


def run_batch(pool, cli, tool, harness, directory, profile, seeds, wat_seeds, args):
    check([
        *cli, "synth", "--seed", str(seeds.start), "--count", str(len(seeds)),
        "--out-dir", str(directory), "--profile", profile,
        "--max-functions", str(args.max_functions), "--max-depth", str(args.max_depth),
    ], "synth")
    jobs = [
        pool.submit(prepare, cli, tool, directory, seed, seed in wat_seeds)
        for seed in seeds
    ]
    rows, failure = [], None
    for seed, job in zip(seeds, jobs):
        try:
            rows.append(job.result())
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            failure = {"seed": str(seed), "reason": str(error)}
            break
    # Finish the runtime checks for preceding seeds before reporting the lowest failure.
    node = subprocess.run(
        ["node", str(harness)], input=json.dumps(rows), capture_output=True,
        encoding="utf-8", cwd=ROOT, timeout=75,
    )
    if not node.stdout.strip():
        raise RuntimeError(f"Node harness: {diagnostic(node)}")
    result = json.loads(node.stdout)
    return result["verified"], result.get("failure", failure)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=PROFILES, action="append")
    parser.add_argument("--start-seed", type=int, default=0)
    parser.add_argument("--cases-per-profile", type=int, default=1250)
    parser.add_argument("--wat-count", type=int, help="Total WAT cases, evenly sampled")
    parser.add_argument("--max-functions", type=int, default=8)
    parser.add_argument("--max-depth", type=int, default=4)
    parser.add_argument("--jobs", type=int, default=8)
    parser.add_argument("--out", type=Path, default=OUT / "property-results.json")
    args = parser.parse_args()
    profiles = tuple(dict.fromkeys(args.profile or PROFILES))
    total = len(profiles) * args.cases_per_profile
    wat_count = args.wat_count if args.wat_count is not None else (total + 9) // 10
    if args.cases_per_profile < 1 or args.jobs < 1 or not 0 <= wat_count <= total:
        parser.error("use positive cases/jobs and a WAT count within the total")
    if not 0 <= args.start_seed <= 2**64 - total:
        parser.error("seed interval must fit in UInt64")
    if not (1 <= args.max_functions <= 64 and 0 <= args.max_depth <= 16):
        parser.error("max-functions must be in 1..64 and max-depth in 0..16")
    cli, tool = find_cli_cmd(), shutil.which("wasm-tools")
    if cli[0] == "moon" or not tool or not shutil.which("node"):
        parser.error("native CLI, wasm-tools and Node.js are required")

    modules, three_way, runtime = Counter(), Counter(), {}
    baseline = Counter()
    failure = None
    with (
        tempfile.TemporaryDirectory(prefix="moon-wasm-property-") as tmp,
        ThreadPoolExecutor(max_workers=args.jobs) as pool,
    ):
        root = Path(tmp)
        harness = root / "runtime.js"
        harness.write_text(NODE_HARNESS, encoding="utf-8")
        for i, profile in enumerate(profiles):
            start = args.start_seed + i * args.cases_per_profile
            stop = start + args.cases_per_profile
            for batch_start in range(start, stop, BATCH_SIZE):
                directory = root / profile / str(batch_start)
                seeds = range(batch_start, min(batch_start + BATCH_SIZE, stop))
                wat = {
                    seed for seed in seeds
                    if (seed - args.start_seed) * wat_count % total + wat_count >= total
                }
                verified, failure = run_batch(
                    pool, cli, tool, harness, directory, profile, seeds, wat, args,
                )
                for row in verified:
                    modules[profile] += 1
                    three_way["input"] += 1
                    baseline.update(row["baseline"])
                    for label, counts in row["variants"].items():
                        three_way[label] += 1
                        runtime.setdefault(label, Counter()).update(counts)
                if failure:
                    failure["profile"] = profile
                    failure["reproduce"] = (
                        f"python demo/verify_property.py --profile {profile} "
                        f"--start-seed {failure['seed']} --cases-per-profile 1 --wat-count 1 "
                        f"--max-functions {args.max_functions} --max-depth {args.max_depth} "
                        "--out demo/out/property-repro.json"
                    )
                    break
                shutil.rmtree(directory)
                passed = sum(modules.values())
                if passed % 250 == 0 or passed == total:
                    print(f"[PROPERTY] {passed}/{total} modules", flush=True)
            if failure:
                break
    report = {
        "node": check(["node", "--version"], "Node version"),
        "wasm_tools": check([tool, "--version"], "wasm-tools version"),
        "start_seed": args.start_seed,
        "cases_per_profile": args.cases_per_profile,
        "max_functions": args.max_functions,
        "max_depth": args.max_depth,
        "modules": {profile: modules[profile] for profile in profiles},
        "three_way_validated": three_way,
        "wat_roundtrips": three_way["wat"],
        "baseline_calls": baseline,
        "equivalent_calls": runtime,
        "failure": failure,
    }
    summary = json.dumps(report, indent=2)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(summary + "\n", encoding="utf-8")
    print(summary)
    return int(failure is not None)


if __name__ == "__main__":
    raise SystemExit(main())
