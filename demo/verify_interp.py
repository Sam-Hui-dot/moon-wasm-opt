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

from verify_oracle import regression_tools, FIXTURES, OUT, ROOT, find_cli_cmd
from verify_validate import convert, directive_kind, known_conversion_skip, top_level_directives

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

SPECTEST = """
(module
 (func (export "print"))
 (func (export "print_i32") (param i32))
 (func (export "print_i64") (param i64))
 (func (export "print_f32") (param f32))
 (func (export "print_f64") (param f64))
 (func (export "print_i32_f32") (param i32 f32))
 (func (export "print_f64_f64") (param f64 f64))
 (global (export "global_i32") i32 (i32.const 666))
 (global (export "global_i64") i64 (i64.const 666))
 (global (export "global_f32") f32 (f32.const 666.6))
 (global (export "global_f64") f64 (f64.const 666.6))
 (table (export "table") 10 20 funcref)
 (table (export "table64") i64 10 20 funcref)
 (memory (export "memory") 1 2))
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
    if arg["type"] not in SCALARS | {"externref", "anyref"}:
        raise ValueError(arg["type"])
    return arg


def expected_values(case):
    return case.get("expected", [])


def expected_trap(case):
    if case["type"] == "assert_exception":
        return "uncaught-exception"
    if case["type"] == "assert_unlinkable":
        return "link-error"
    if case["text"].startswith("uninitialized element "):
        return "indirect-call-null"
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
    if expected["type"] == "either":
        return equal_value(actual, expected["values"], js=js)
    kind, raw = expected["type"], expected.get("value")
    if raw == "null" or kind in ("refnull", "nullref", "nullfuncref", "nullexternref", "nullexnref"):
        return actual["type"] == "null"
    if kind in ("anyref", "eqref", "structref", "arrayref"):
        actual_type = actual["type"]
        if js and raw is None and actual_type == "gcref":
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
    if case["type"] == "assert_unlinkable" and not js:
        return actual.get("trap") == "link-error" and actual["error"].startswith(case["text"] + " ")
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
    return [(e["values"][0] if e["type"] == "either" else e)["type"] for e in expected_values(case)]


STATIC = {"assert_invalid", "assert_malformed", "assert_invalid_custom", "assert_malformed_custom"}
ASSERTIONS = {"assert_return", "assert_trap", "assert_exception", "assert_exhaustion",
              "assert_unlinkable", "assert_uninstantiable"}


def read_suite(tools, source, directory, suite):
    commands, error = convert(tools, source, directory)
    if commands is not None:
        return commands, []
    # Isolate unparseable legacy modules. Preserve every subsequent directive
    # and its original source location, including registrations and assertions.
    commands, notes = [], []
    for index, (line, raw) in enumerate(top_level_directives(source.read_bytes())):
        kind = directive_kind(raw)
        if kind in STATIC:
            continue
        sub = directory / str(index)
        sub.mkdir()
        path = sub / source.name
        path.write_bytes(raw)
        items, reason = convert(tools, path, sub)
        if items is None:
            if not known_conversion_skip(suite, line, reason) or kind != "module":
                raise RuntimeError(f"{suite}:{line}: {reason}\n{error}")
            notes.append({"line": line, "reason": reason})
            commands.append({"type": "unparsed_module", "line": line})
            continue
        for case in items:
            case["line"] += line - 1
            for key in ("binary_filename", "filename"):
                if key in case:
                    case[key] = str(sub / case[key])
            commands.append(case)
    return commands, notes


def spec_suite(cli, tools, harness, root, suite_id, source):
    directory = root / suite_id.replace("/", "-")
    commands, notes = read_suite(tools, source, directory, suite_id)
    cases, steps = [], []
    assertions = Counter()
    failures, skips, node_limits = [], [], []
    counts = Counter()
    blocked = None
    for case in commands:
        kind = case["type"]
        if kind in STATIC:
            continue
        if kind == "unparsed_module":
            blocked = case["line"]
            continue
        if kind in {"module", "module_instance"}:
            blocked = None
        step = {"type": kind}
        if kind == "module_instance":
            step.update(module=case["module"], name=case.get("instance"))
        elif kind in {"module", "module_definition", "assert_unlinkable", "assert_uninstantiable"}:
            path = directory / case.get("binary_filename", case["filename"])
            if path.suffix == ".wat":
                binary = path.with_suffix(".parsed.wasm")
                checked_run([tools, "parse", str(path), "-o", str(binary)])
                path = binary
            step.update(path=str(path), name=case.get("name"))
        elif kind == "register":
            step.update({"module": case.get("name"), "as": case["as"]})
        elif kind in ASSERTIONS | {"action"}:
            action = case["action"]
            if blocked is not None and "module" not in action and kind in ASSERTIONS:
                skips.append({"line": case["line"], "type": kind, "module_line": blocked,
                              "reason": "wasm-tools cannot parse legacy exception module"})
                continue
            step.update(module=action.get("module"), types=type_hints(case))
            if action["type"] == "get":
                step["global"] = action["field"]
            else:
                step.update(func=action["field"], args=[normalize_arg(a) for a in action["args"]])
        else:
            raise ValueError(f"{suite_id}: unexpected directive {case}")
        cases.append(case)
        steps.append(step)

    if steps:
        script = directory / "session.json"
        script.write_text(json.dumps(steps), encoding="utf-8")
        moon_rows = process_json([*cli, "run", "--session", str(script), "--fuel", FUEL])
        js_rows = node(harness, {"commands": steps, "host": str(root / "spectest.wasm")})
        if not isinstance(moon_rows, list):
            raise RuntimeError(f"{suite_id}: {moon_rows}")
        for case, result, external in zip(cases, moon_rows, js_rows, strict=True):
            kind = case["type"]
            if kind in ASSERTIONS:
                assertions[kind] += 1
            if kind not in ASSERTIONS:
                if result.get("ok") and (external.get("ok") or "results" in external):
                    counts[kind] += 1
                    continue
                if (kind in {"module", "module_definition"} and result.get("ok")
                        and external.get("name") == "CompileError"
                        and "larger than implementation limit" in external["error"]):
                    counts[kind] += 1
                    counts["V8 size limit"] += 1
                    node_limits.append({"line": case["line"], "node": external})
                    continue
            elif assert_result(case, result):
                if assert_result(case, external, js=True):
                    counts["spec_and_node"] += 1
                    continue
                # array.init_elem can fail both the destination and source
                # checks. Require the precise spec trap from MoonBit first.
                if (result.get("trap") == "array-out-of-bounds"
                        and external.get("message") == "element segment out of bounds"):
                    counts["spec_only"] += 1
                    counts["V8 array/segment bounds precedence"] += 1
                    node_limits.append({"line": case["line"], "actual": result, "node": external})
                    continue
            failures.append({"line": case["line"], "case": case, "actual": result, "node": external})
    return {"suite": suite_id, "counts": dict(counts), "skips": skips,
            "failures": failures, "parser_notes": notes, "node_limits": node_limits,
            "assertions": dict(assertions)}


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
    parser.add_argument("--spec-dir", type=Path, default=ROOT / ".spec-oracle", help=f"WebAssembly/spec checkout at {PIN}")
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
    provenance = regression_tools(cli, tools, spec)
    test = spec / "test"
    available = {p.relative_to(test).as_posix(): p for p in sorted(test.rglob("*.wast"))}
    if not args.suite and len(available) != 266:
        parser.error(f"expected 266 WAST files, found {len(available)}")
    selected = set()
    for name in args.suite or available:
        selected.add(name if name in available else f"core/{name}")
    suites = [(name, p) for name, p in available.items() if name in selected]
    if not suites:
        parser.error("no selected spec suites found")

    with tempfile.TemporaryDirectory(prefix="moon-interp-", dir=OUT) as tmp, ThreadPoolExecutor(args.jobs) as pool:
        directory = Path(tmp)
        harness = ROOT / "demo/interp_oracle.cjs"
        host = directory / "spectest.wat"
        host.write_text(SPECTEST, encoding="utf-8")
        checked_run([tools, "parse", str(host), "-o", str(host.with_suffix(".wasm"))])
        spec_rows = []
        for row in pool.map(lambda suite: spec_suite(cli, tools, harness, directory, *suite), suites):
            spec_rows.append(row)
            print(f"[SPEC] {row['suite']}: {row['counts']}, {len(row['skips'])} skipped, {len(row['failures'])} failed")
        counts = sum((Counter(row["counts"]) for row in spec_rows), Counter())
        counts["skipped"] = sum(len(row["skips"]) for row in spec_rows)
        counts["failed"] = sum(len(row["failures"]) for row in spec_rows)
        counts["passed"] = counts["spec_and_node"] + counts["spec_only"]
        counts["examined_suites"] = len(spec_rows)
        counts["assertion_suites"] = sum(bool(row["counts"].get("spec_and_node") or
                                                row["counts"].get("spec_only")) for row in spec_rows)
        counts["executed_suites"] = sum(bool(row["counts"]) for row in spec_rows)
        report = {
            "assertions": dict(sum((Counter(row["assertions"]) for row in spec_rows), Counter())),
            "skip_reasons": dict(Counter(x["reason"] for row in spec_rows for x in row["skips"])),
            **provenance, "spec_snapshot": PIN, "spec": dict(counts), "suites": spec_rows,
            "missing_suites": sorted(selected - {name for name, _ in suites}),
        }
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"[SPEC TOTAL] {dict(counts)}; skip reasons: {report['skip_reasons']}")
        if counts["failed"] or report["missing_suites"]:
            raise SystemExit(f"Spec differences or missing suites; see {args.out}")
        if not args.suite and (counts["assertion_suites"] < 180 or counts["passed"] < 35000):
            raise SystemExit("Interpreter spec coverage below the required minimum")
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
