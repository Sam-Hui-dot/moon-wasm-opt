"""Compare the MoonBit interpreter with spec assertions and Node WebAssembly."""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

from verify_oracle import FIXTURES, OUT, ROOT, find_cli_cmd
from verify_spec import (
    BASELINE_CORE_SUITES, BASELINE_GC_SUITES, compile_suite, discover_wast_files,
)

PIN = "4be0857b2e017869ed4c1e7e834a08bdada5caf8"
FUEL = "50000000"
SCALARS = {"i32", "i64", "f32", "f64"}
TRAPS = {
    "unreachable": "unreachable",
    "integer divide by zero": "integer-divide-by-zero",
    "integer overflow": "integer-overflow",
    "invalid conversion to integer": "invalid-conversion-to-integer",
    "out of bounds memory access": "memory-out-of-bounds",
    "out of bounds table access": "table-out-of-bounds",
    "undefined element": "table-out-of-bounds",
    "out of bounds array access": "array-out-of-bounds",
    "array element access out of bounds": "array-out-of-bounds",
    "uninitialized element": "indirect-call-null",
    "indirect call type mismatch": "indirect-call-type-mismatch",
    "null function reference": "null-reference",
    "null reference": "null-reference",
    "null i31 reference": "null-reference",
    "null structure reference": "null-reference",
    "null array reference": "null-reference",
    "null exception reference": "null-reference",
    "cast failure": "cast-failure",
    "call stack exhausted": "stack-exhausted",
}

NODE = r"""
const fs = require("node:fs");
const dv = new DataView(new ArrayBuffer(8));
const externs = new Map();
function argument(x) {
  if (x === null) return null;
  if (x.type === "externref") {
    if (!externs.has(x.value)) externs.set(x.value, {externId: x.value});
    return externs.get(x.value);
  }
  const bits = BigInt(x.value);
  switch (x.type) {
    case "i32": return Number(BigInt.asIntN(32, bits));
    case "i64": return BigInt.asIntN(64, bits);
    case "f32": dv.setUint32(0, Number(bits)); return dv.getFloat32(0);
    case "f64": dv.setBigUint64(0, bits); return dv.getFloat64(0);
  }
  throw new Error("unsupported argument " + x.type);
}
function value(v, type) {
  if (v === null) return {type: "null", value: "null"};
  if (type === "externref")
    return {type, value: v?.externId ?? "ref"};
  if (type === "anyref" && typeof v === "object" && Object.hasOwn(v, "externId"))
    return {type, value: v.externId};
  if (typeof v === "function") return {type: "funcref", value: "ref"};
  if (typeof v === "object") {
    if (Object.hasOwn(v, "externId")) return {type: "externref", value: v.externId};
    return {type: "gcref", value: "ref"};
  }
  if (typeof v === "bigint") return {type: "i64", value: BigInt.asUintN(64, v).toString()};
  if (typeof v !== "number") throw new Error("unexpected JS result " + String(v));
  if (type === "i31ref") return {type, value: String(v)};
  if (type === "f32" || type === "f64") {
    const f32 = type === "f32";
    if (f32) dv.setFloat32(0, v); else dv.setFloat64(0, v);
    return {type, value: String(f32 ? dv.getUint32(0) : dv.getBigUint64(0))};
  }
  return {type: "i32", value: String(v >>> 0)};
}
function failure(error) {
  const msg = String(error.message || error);
  if (error instanceof WebAssembly.Exception) return {trap: "uncaught-exception"};
  if (error instanceof RangeError && /stack/i.test(msg)) return {trap: "stack-exhausted"};
  if (!(error instanceof WebAssembly.RuntimeError)) return {error: msg, name: error.name};
  const patterns = [
    [/out of bounds memory|memory access out of bounds|data segment.*out of bounds/i, "memory-out-of-bounds"],
    [/table index is out of bounds|table out of bounds|element segment.*out of bounds/i, "table-out-of-bounds"],
    [/array element access out of bounds|array out of bounds/i, "array-out-of-bounds"],
    [/null function or function signature mismatch/i, "indirect-call"],
    [/null dereference|null reference|dereferencing a null pointer/i, "null-reference"],
    [/illegal cast|cast failure/i, "cast-failure"],
    [/divide by zero|remainder by zero/i, "integer-divide-by-zero"],
    [/divide result unrepresentable/i, "integer-overflow"],
    [/float unrepresentable|float-to-integer/i, "float-trunc"],
    [/unreachable/i, "unreachable"],
  ];
  for (const [pattern, trap] of patterns) if (pattern.test(msg)) return {trap};
  return {error: msg};
}
function evaluate(job) {
  let instance;
  try {
    const module = new WebAssembly.Module(fs.readFileSync(job.path));
    const imports = WebAssembly.Module.imports(module);
    if (imports.length) return {skip: "host imports", modules: imports.map(entry => entry.module)};
    if (!job.actions.length && !job.instantiate) return {};
    instance = new WebAssembly.Instance(module);
  } catch (error) { return failure(error); }
  return {actions: job.actions.map((action, i) => {
    if (action.skip) return {skip: action.skip};
    if ((action.args || []).some(arg => arg?.type === "v128"))
      return {skip: "V8 value embedding"};
    const types = job.types[i];
    try {
      const result = action.global !== undefined
        ? instance.exports[action.global].value
        : instance.exports[action.func](...(action.args || []).map(argument));
      const results = result === undefined ? [] : Array.isArray(result) ? result : [result];
      return {results: results.map((v, j) => value(v, types[j]))};
    } catch (error) {
      // V8 rejects the JS boundary of SIMD-typed exports.
      if (error instanceof TypeError && /incompatible.*type|type incompatibility/i.test(error.message))
        return {skip: "V8 value embedding"};
      return failure(error);
    }
  })};
}
console.log(JSON.stringify(JSON.parse(fs.readFileSync(0, "utf8")).map(evaluate)));
"""


def process_json(command, payload=None):
    result = subprocess.run(
        command, input=None if payload is None else json.dumps(payload),
        capture_output=True, encoding="utf-8", timeout=120, cwd=ROOT,
    )
    try:
        value = json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise RuntimeError(f"{command}: exit {result.returncode}\n{result.stdout}\n{result.stderr}") from error
    if result.returncode not in (0, 1, 2):
        raise RuntimeError(f"{command}: exit {result.returncode}\n{result.stderr}")
    return value


def node(harness, jobs):
    return process_json(["node", "--experimental-wasm-exnref", str(harness)], jobs)


def moon(cli, binary, script, actions, compare=None):
    script.write_text(json.dumps(actions), encoding="utf-8")
    cmd = [*cli, "run", str(binary), "--script", str(script), "--fuel", FUEL]
    if compare is not None:
        cmd.extend(["--compare", str(compare)])
    return process_json(cmd)


def normalize_arg(arg):
    if arg.get("value") == "null":
        return None
    if arg["type"] == "v128":
        n = int(arg["lane_type"][1:])
        bits = sum((int(lane) % (1 << n)) << (i * n) for i, lane in enumerate(arg["value"]))
        return {"type": "v128", "value": f"{bits % (1 << 64)}:{bits >> 64}"}
    if arg["type"] not in SCALARS | {"externref"}:
        raise ValueError(arg["type"])
    return arg


def expected_values(case):
    return case.get("expected", [])


def expected_trap(case):
    if case["type"] == "assert_exception":
        return "uncaught-exception"
    return TRAPS.get(case["text"])


def float_matches(actual, expected, size, *, js=False):
    mantissa = 23 if size == 32 else 52
    mask = (1 << mantissa) - 1
    exponent = ((1 << (size - mantissa - 1)) - 1) << mantissa
    bits = int(actual)
    low = bits & mask
    if expected == "nan:canonical":
        return (bits & exponent) == exponent and low == (1 << (mantissa - 1))
    if expected == "nan:arithmetic":
        return (bits & exponent) == exponent and bool(low & (1 << (mantissa - 1)))
    target = int(expected) & ((1 << size) - 1)
    if js and target & exponent == exponent and target & mask:
        # JS is allowed to quiet/canonicalize NaNs at its embedding boundary.
        return bits & exponent == exponent and bool(low)
    return bits == target


def equal_value(actual, expected, *, js=False):
    if isinstance(expected, list):
        return any(equal_value(actual, variant, js=js) for variant in expected)
    kind, raw = expected["type"], expected.get("value")
    if raw == "null" or kind in ("refnull", "nullref", "nullfuncref", "nullexternref", "nullexnref"):
        return actual["type"] == "null"
    if kind in ("anyref", "eqref", "structref", "arrayref"):
        actual_type = actual["type"]
        if js and actual_type == "gcref":
            return True
        if kind in ("anyref", "eqref"):
            if raw is not None:
                return actual_type == kind and actual["value"] == raw
            return actual_type in {"structref", "arrayref", "i31ref"} or (
                kind == "anyref" and actual_type == "anyref"
            )
        return actual_type == kind
    if kind in ("funcref", "externref", "exnref", "i31ref"):
        return actual["type"] == kind and (raw is None or str(raw) == actual["value"])
    if actual["type"] != kind:
        return False
    if kind in ("i32", "i64"):
        return int(actual["value"]) == int(raw) % (1 << int(kind[1:]))
    if kind in ("f32", "f64"):
        return float_matches(actual["value"], raw, int(kind[1:]), js=js)
    if kind == "v128":
        lo, hi = map(int, actual["value"].split(":"))
        bits = lo | (hi << 64)
        lane_type = expected["lane_type"]
        width = int(lane_type[1:])
        mask = (1 << width) - 1
        for i, lane in enumerate(raw):
            value = (bits >> (width * i)) & mask
            if lane_type.startswith("f"):
                if not float_matches(value, lane, width):
                    return False
            elif value != (int(lane) & mask):
                return False
        return True
    return False


def allows_node_trap(interp, v8):
    return interp == v8 or (
        v8 == "indirect-call" and interp in {"indirect-call-null", "indirect-call-type-mismatch"}
    ) or (
        v8 == "float-trunc" and interp in {"invalid-conversion-to-integer", "integer-overflow"}
    )


def assert_result(case, actual, *, js=False):
    if case["type"] not in ("assert_return", "action"):
        expected = expected_trap(case)
        if expected is None:
            return False
        return allows_node_trap(expected, actual.get("trap")) if js else actual.get("trap") == expected
    results = actual.get("results")
    if results is None:
        return False
    if case["type"] == "action":
        return True
    expect = expected_values(case)
    return len(results) == len(expect) and all(
        equal_value(a, e, js=js) for a, e in zip(results, expect)
    )


def type_hints(case):
    return [(e[0] if isinstance(e, list) else e)["type"] for e in expected_values(case)]


def is_signaling_reinterpret(case):
    action = case.get("action", {})
    if action.get("field") not in {"i32.reinterpret_f32", "i64.reinterpret_f64"}:
        return False
    arg = action["args"][0]
    n = 23 if arg["type"] == "f32" else 52
    exponent = 0xFF if n == 23 else 0x7FF
    bits = int(arg["value"])
    return (bits >> n) & exponent == exponent and 0 < bits & ((1 << n) - 1) < 1 << (n - 1)


def spec_suite(cli, tools, harness, root, suite_id, source):
    directory = root / suite_id.replace("/", "-")
    directory.mkdir()
    manifest = directory / "suite.json"
    converted, omitted = compile_suite(tools, suite_id, source, directory, manifest)
    if converted.returncode:
        raise RuntimeError(f"{suite_id}: {converted.stderr}")
    commands = json.loads(manifest.read_text(encoding="utf-8"))["commands"]
    jobs, named, definitions = [], {}, {}
    current = None
    registered = {}
    failures, skips = [], []
    counts = Counter()
    assertions = {"assert_return", "assert_trap", "assert_exception", "assert_exhaustion"}

    def new_job(file, line, cases=()):
        path = directory / file
        if path.suffix == ".wat":
            binary = path.with_suffix(".parsed.wasm")
            checked_run([tools, "parse", str(path), "-o", str(binary)])
            path = binary
        job = {"path": str(path), "cases": list(cases), "actions": [], "types": [],
               "line": line, "depends_on": dict(registered)}
        jobs.append(job)
        return len(jobs) - 1

    for case in commands:
        kind = case["type"]
        if kind == "module_definition":
            if "name" in case:
                definitions[case["name"]] = case["filename"]
        elif kind in ("module", "module_instance"):
            file = case["filename"] if kind == "module" else definitions[case["module"]]
            current = new_job(file, case["line"])
            name = case.get("name", case.get("instance"))
            if name:
                named[name] = current
        elif kind == "register":
            target = named.get(case["name"]) if case.get("name") else current
            if target is not None:
                registered[case["as"]] = target
        elif kind == "assert_uninstantiable":
            new_job(case["filename"], case["line"], [case])
        elif kind in assertions | {"action"}:
            action = case["action"]
            job = named.get(action["module"]) if action.get("module") else current
            if job is None:
                if kind in assertions:
                    skips.append({"line": case["line"], "reason": "no module instance"})
                continue
            try:
                call = {"global": action["field"]} if action["type"] == "get" else {
                    "func": action["field"], "args": [normalize_arg(arg) for arg in action.get("args", [])],
                }
            except ValueError as error:
                call = {"skip": f"unsupported host argument {error}"}
            job = jobs[job]
            job["cases"].append(case)
            job["actions"].append(call)
            job["types"].append(type_hints(case))

    observed = node(harness, [
        {**job, "instantiate": bool(job["cases"] and not job["actions"])}
        for job in jobs
    ])
    tainted = {}
    for job, v8 in zip(jobs, observed, strict=True):
        if v8.get("skip") == "host imports":
            for name in v8["modules"]:
                if name in job["depends_on"]:
                    tainted.setdefault(job["depends_on"][name], job["line"])
    script = directory / "invoke.json"
    for index, (job, v8) in enumerate(zip(jobs, observed, strict=True)):
        cases = job["cases"]
        if not cases:
            continue
        if "skip" in v8:
            skips.extend({"line": c["line"], "reason": v8["skip"]} for c in cases if c["type"] != "action")
            continue
        calls = []
        for call in job["actions"]:
            # Keep sequence indices stable with skipped argument embeddings.
            calls.append({"func": ""} if "skip" in call else call)
        interpreted = moon(cli, job["path"], script, calls)
        if cases[0]["type"] == "assert_uninstantiable":
            outcomes = [(cases[0], {}, interpreted, v8)]
        elif "actions" in interpreted and "actions" in v8:
            outcomes = zip(cases, job["actions"], interpreted["actions"], v8["actions"], strict=True)
        else:
            outcomes = ((c, {}, interpreted, v8) for c in cases)
        for case, call, result, external in outcomes:
            line = case["line"]
            if index in tainted and line > tainted[index]:
                if case["type"] != "action":
                    skips.append({"line": line, "reason": "depends on registered module linking"})
                continue
            if case["type"] == "action":
                if "skip" not in call and not result.get("ok"):
                    failures.append({"line": line, "actual": result, "node": external})
                continue
            reason = call.get("skip")
            if result.get("trap") == "unsupported" and result.get("error", "").startswith("SIMD opcode "):
                reason = result["error"]
            if reason:
                skips.append({"line": line, "reason": reason})
                continue
            if not assert_result(case, result):
                failures.append({"line": line, "case": case, "actual": result, "node": external})
            elif (suite_id == "gc/array_init_elem.wast" and line in (92, 93)
                  and external.get("trap") == "table-out-of-bounds"):
                counts["spec_only"] += 1
                counts["V8 array/segment bounds precedence"] += 1
            elif "skip" in external or is_signaling_reinterpret(case):
                counts["spec_only"] += 1
                counts[external.get("skip", "V8 signaling NaN embedding")] += 1
            elif not assert_result(case, external, js=True):
                failures.append({"line": line, "case": case, "actual": result, "node": external})
            else:
                counts["spec_and_node"] += 1
    return {"suite": suite_id, "counts": dict(counts), "skips": skips, "failures": failures, "parser_notes": omitted}


def action(func, *values):
    return {"func": func, "args": [
        {"type": "f64", "value": str(struct.unpack("<Q", struct.pack("<d", v))[0])}
        if isinstance(v, float) else {"type": "i32", "value": str(v)}
        for v in values
    ]}


KERNEL_CASES = (
    [action("fib", x) for x in (0, 1, 10, 25)]
    + [action("gcd", x, y) for x, y in ((48, 18), (1071, 462), (-99, 36))]
    + [action("hash_mix", x, y) for x, y in ((12345, 50), (-777, 100))]
    + [action("sum_weighted", x) for x in (0, 25, 100)]
    + [action("gc_point_score", x) for x in (0, 15, 60)]
    + [action("dispatch_score", x, y) for x, y in ((0, 7), (1, 13), (2, -5), (3, 12), (4, -9), (4, 19), (99, 42))]
    + [action("float_clamp_flag", x) for x in (-5.0, -0.0, 0.0, 50.0, 150.0, float("nan"))]
    + [action(name, x, y) for name in ("dup_calc_a", "dup_calc_b") for x, y in ((7, 13), (-42, 99))]
)


def checked_run(cmd):
    subprocess.run(cmd, cwd=ROOT, capture_output=True, check=True, timeout=120)


def differential_file(cli, directory, binary, calls):
    label = binary.stem
    optimized = directory / f"{label}-opt.wasm"
    checked_run([*cli, "opt", str(binary), "-Oz", "--out", str(optimized)])
    execution = moon(cli, binary, directory / f"{label}.json", calls, compare=optimized)
    if not execution.get("ok"):
        raise RuntimeError(f"{label}: interpreter original and optimized differ: {execution}")
    results = execution["before"]["actions"]
    for result in results:
        if result.get("trap") in {
            "unsupported", "stack-exhausted", "fuel-exhausted", "resource-limit",
            "invalid-argument", "link-error",
        }:
            raise RuntimeError(f"{label}: incomplete execution: {result}")
    types = [[v["type"] for v in output.get("results", [])] for output in results]
    jobs = [{"path": str(path), "actions": calls, "types": types} for path in (binary, optimized)]
    return label, results, jobs


def compare_differential(harness, rows):
    jobs = [job for _, _, jobs in rows for job in jobs]
    results = iter(node(harness, jobs))
    totals = []
    for label, expected, _ in rows:
        for variant in ("original", "-Oz"):
            observed = next(results)
            if "actions" not in observed:
                raise RuntimeError(f"{label} {variant}: {observed}")
            for i, (a, b) in enumerate(zip(expected, observed["actions"], strict=True)):
                if "trap" in a:
                    equal = allows_node_trap(a["trap"], b.get("trap"))
                else:
                    left, right = a["results"], b.get("results")
                    equal = right is not None and len(left) == len(right) and all(
                        equal_value(v, e, js=True) for v, e in zip(right, left)
                    )
                if not equal:
                    raise RuntimeError(f"{label} {variant} call {i}: interpreter {a}, Node {b}")
        totals.append({"module": label, "calls": len(expected), "traps": sum("trap" in x for x in expected)})
    return totals


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--spec-dir", type=Path, required=True, help=f"WebAssembly/spec checkout at {PIN}")
    parser.add_argument("--cases-per-profile", type=int, default=180)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--cli", type=Path, help="Path to a native release build")
    parser.add_argument("--suite", action="append", help="Limit the spec path to a suite such as gc/struct.wast")
    parser.add_argument("--spec-only", action="store_true")
    parser.add_argument("--out", type=Path, default=OUT / "interp-results.json")
    args = parser.parse_args()
    if args.jobs < 1 or args.cases_per_profile < 1:
        parser.error("--jobs and --cases-per-profile must be positive")
    spec = args.spec_dir.resolve()
    if (spec / ".git").exists():
        head = subprocess.check_output(["git", "-C", spec, "rev-parse", "HEAD"], text=True).strip()
        if head != PIN:
            parser.error(f"expected spec at {PIN}, found {head}")
    elif spec.name != f"spec-{PIN}":
        parser.error(f"expected a git checkout or the official spec-{PIN} archive directory")
    tools = shutil.which("wasm-tools")
    cli = [str(args.cli.resolve())] if args.cli else find_cli_cmd()
    if tools is None or not shutil.which("node") or len(cli) != 1:
        parser.error("wasm-tools, Node and a native release CLI are required")
    selected = set(args.suite or (
        {f"core/{name}" for name in BASELINE_CORE_SUITES
         if not name.startswith(("memory_", "simd_"))}
        | {f"core/{name}" for name in ("memory_grow.wast", "memory_trap.wast")}
        | {"bulk-memory/memory_copy.wast", "bulk-memory/memory_fill.wast",
           "bulk-memory/memory_init.wast", "bulk-memory/table_copy.wast",
           "bulk-memory/table_fill.wast", "bulk-memory/table_init.wast",
           "simd/simd_const.wast", "simd/simd_i32x4_arith.wast"}
        | {f"gc/{name}" for name in BASELINE_GC_SUITES
           if name not in {"rec.wast", "type-equivalence.wast", "br_on_null.wast", "br_on_non_null.wast",
                           "call_ref.wast", "return_call_ref.wast", "ref_as_non_null.wast"}}
        | {"core/call_ref.wast", "core/return_call_ref.wast", "core/ref_as_non_null.wast",
           "core/br_on_null.wast", "core/br_on_non_null.wast", "core/ref.wast",
           "core/type-equivalence.wast", "core/table_size.wast", "gc/extern.wast", "gc/array_fill.wast"}
        | {"core/start.wast", "core/table_grow.wast",
           "gc/array_new_elem.wast", "gc/array_init_data.wast", "gc/array_init_elem.wast",
           "exceptions/try_table.wast", "exceptions/throw.wast", "exceptions/throw_ref.wast"}
    ))
    suites = discover_wast_files(spec)
    for group in ("exceptions", "bulk-memory", "simd"):
        suites.extend((group, p) for p in sorted((spec / "test/core" / group).glob("*.wast")))
    suites = [(f"{group}/{p.name}", p) for group, p in suites if f"{group}/{p.name}" in selected]
    if not suites:
        parser.error("no selected spec suites found")

    with tempfile.TemporaryDirectory(prefix="moon-interp-", dir=OUT) as tmp, ThreadPoolExecutor(args.jobs) as pool:
        directory = Path(tmp)
        harness = directory / "node.js"
        harness.write_text(NODE, encoding="utf-8")
        spec_rows = []
        for row in pool.map(lambda suite: spec_suite(cli, tools, harness, directory, *suite), suites):
            spec_rows.append(row)
            print(f"[SPEC] {row['suite']}: {row['counts']}, {len(row['skips'])} skipped, {len(row['failures'])} failed")
        counts = sum((Counter(row["counts"]) for row in spec_rows), Counter())
        counts["skipped"] = sum(len(row["skips"]) for row in spec_rows)
        counts["failed"] = sum(len(row["failures"]) for row in spec_rows)
        report = {
            "spec_snapshot": PIN, "spec": dict(counts), "suites": spec_rows,
            "missing_suites": sorted(selected - {name for name, _ in suites}),
        }
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"[SPEC TOTAL] {dict(counts)}")
        if counts["failed"] or report["missing_suites"]:
            raise SystemExit(f"Spec differences or missing suites; see {args.out}")
        if not args.spec_only:
            real = [
                (FIXTURES / f"moonbit-kernel-{suffix}.wasm", KERNEL_CASES)
                for suffix in ("wasm", "wasmgc")
            ] + [(FIXTURES / "moonbit-self-lib-wasmgc.wasm", [
                action("self_opt_checksum", s) for s in (0, 1, 42, -1337, 99999)
            ])]
            real_rows = [differential_file(cli, directory, binary, cases) for binary, cases in real]
            report["real"] = compare_differential(harness, real_rows)
            checksums = [int(row["results"][0]["value"]) for row in real_rows[-1][1]]
            if not all(0 < v < 2**31 for v in checksums):
                raise RuntimeError(f"non-positive self-host checksums: {checksums}")
            report["self_checksums"] = checksums
            print(f"[REAL] {report['real']}, self checksums={checksums}")
            report["synthetic"] = {}
            for i, profile in enumerate(("core", "multivalue", "gc")):
                group = directory / profile
                group.mkdir()
                start = i * args.cases_per_profile
                checked_run([*cli, "synth", "--seed", str(start), "--count", str(args.cases_per_profile),
                             "--out-dir", str(group), "--profile", profile])
                def run_seed(seed):
                    calls = [action("run", x) for x in (
                        *range(9), -1, -8, 0x7fffffff, -0x80000000, seed, 1, 0,
                    )]
                    return differential_file(cli, group, group / f"{seed}.wasm", calls)
                rows = list(pool.map(run_seed, range(start, start + args.cases_per_profile)))
                report["synthetic"][profile] = compare_differential(harness, rows)
                print(f"[SYNTH] {profile}: {len(rows)} modules, {sum(len(r[1]) for r in rows)} calls")
            args.out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
