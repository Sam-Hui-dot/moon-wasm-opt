"""Reduce W26 evidence, or replay the reduction against the committed receipt."""

import argparse
from collections import Counter
import hashlib
import json
import math
import re
import statistics

import compare_wite as compare
import verify_wasi_wasmtime as wasi
from benchmark_component import summarize
from component_fixtures import PRESETS
from component_runtime import JCO, LICENSE, PINS, REV, digest
from wasi_sections import markdown, profile
from verify_external import COMMUNITY, SHA256
from verify_interp import PIN
from verify_oracle import ROOT, OUT, run

RECEIPT = ROOT / "docs/verification-receipt.json"
FIXED = json.loads((ROOT / "demo/w10-inputs.json").read_text(encoding="utf-8"))["inputs"]
EXTERNAL = SHA256 | COMMUNITY
SIX = {"linear", "self-gc", "wasi-cli", "moon-tla", "moon-zk", "pair-gc"}
PROBES = {"minimal", "interfaces", "qualified", "arithmetic", "nested", "gc-nested", "abi"}
TARGETS = ("wasm", "wasm-gc", "js", "native")
TOOLS = ("baseline", "moon", "v133")


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def unique(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"duplicate key {key}")
        result[key] = value
    return result


def read(path):
    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)


def canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
                      allow_nan=False).encode()


def checksum(value):
    return hashlib.sha256(canonical(value)).hexdigest()


def checked_hash(value):
    require(re.fullmatch("[0-9a-f]{64}", value), "bad SHA-256")
    return value


def positive(value):
    require(type(value) in (int, float) and value > 0 and math.isfinite(value), "invalid measurement")
    return value


def size(value):
    require(type(value) is int, "expected integer bytes")
    return positive(value)


def median(samples, expected, count=3):
    require(len(samples) == count, "wrong sample count")
    observed = statistics.median(positive(s) for s in samples)
    require(observed == positive(expected), "incorrect median")
    return observed


def dimensions(items, expected):
    keys = list(items)
    require(len(keys) == len(expected) and set(keys) == set(expected), f"wrong dimensions: {keys}")


def core_totals(rows):
    result = {k: {"bytes": sum(row[k][0] for row in rows),
                  "ms": round(sum(row[k][1] for row in rows), 4)} for k in ("moon", "v133")}
    result["wins"] = sum(r["moon"][0] < r["v133"][0] for r in rows)
    result["files"] = len(rows)
    return result


def core(reports, cli, binaryen):
    ext, fixed = reports["external"], reports["fixed"]
    require(ext["repeat"] == 3 and ext["warmups"] == 1 and
            ext["validators"] == ["moon", "wasm-tools", "V8"], "external protocol")
    require(ext["sha256"] == EXTERNAL and fixed["inputs"] == FIXED, "unpinned corpus")
    require(ext["cli_sha256"] == fixed["cli_sha256"] == cli and ext["binaryen"] == fixed["environment"]["binaryen"] == binaryen,
            "corpus tools differ")
    dimensions(ext["inputs"], EXTERNAL)
    dimensions(((r["input"], r["preset"]) for r in ext["rows"]),
               {(n, p) for n in EXTERNAL for p in PRESETS})
    checked = unique(((r["fixture"], r["preset"], r["optimizer"]), r) for r in fixed["results"])
    dimensions(checked, {(n, p, t) for n in FIXED for p in PRESETS for t in ("MoonBit", "Binaryen")})
    for (n, p, tool), row in checked.items():
        require(all(row[k] is True for k in ("wasm_tools", "moonbit_validate", "v8"))
                and "error" not in row, "validator failure")
        mismatch = tool == "Binaryen" and n.startswith("moonbit-kernel-")
        require(row["runtime_equivalent"] is (not mismatch) and row["runtime"]
                and not row["runtime"].startswith("SKIP") and
                mismatch == row["runtime"].endswith("export identity changed"), "runtime status")
    summary, hot_pins = {}, {}
    for p in PRESETS:
        timed = reports[p[1:]]
        env = timed["environment"]
        require(timed["preset"] == p and timed["inputs"] == FIXED and env["binaryen"] == binaryen
                and env["binaryen_flags"] == ext["binaryen_flags"] == fixed["environment"]["binaryen_flags"]
                and env["tools"]["current"]["sha256"] == cli
                and env["tools"]["baseline"]["sha256"] == ext["baseline_sha256"], "rotation provenance")
        order = ["baseline", "current", "v133"]
        require(timed["measured_orders"] == [order[i:] + order[:i] for i in range(3)]
                and timed["warmup_order"] == order, "rotation order")
        dimensions(timed["results"], FIXED)
        rows = []
        for n, details in timed["results"].items():
            dimensions(details, ("current", "baseline", "v133"))
            row = {}
            for key, name in zip(TOOLS, ("baseline", "current", "v133")):
                item = details[name]
                checked_hash(item["sha256"])
                b = size(item["bytes"])
                require(sum(item["sections"].values()) + 8 == b, "section size mismatch")
                row[key] = b, median(item["samples"]["wall_ms"], item["medians"]["wall_ms"])
                if key != "baseline":
                    reference = checked[n, p, "MoonBit" if key == "moon" else "Binaryen"]
                    require(reference["after_bytes"] == b and item["sha256"] == reference["sha256"],
                            "fixed output mismatch")
                if p == "-O2":
                    hot_pins[n, key] = (b, checked_hash(item["sha256"]))
            require(details["current"]["sha256"] == details["baseline"]["sha256"], "Core drift")
            rows.append(row)
        for t, name in zip(TOOLS, ("baseline", "current", "v133")):
            require(sum(r[t][1] for r in rows) == timed["sum_medians_ms"][name], "rotation sum")
        external = []
        for item in ext["rows"]:
            if item["preset"] != p:
                continue
            for field in ("matched", "validated", "samples_ms", "sha256"):
                dimensions(item[field], ("moon", "binaryen", "baseline"))
            row = {}
            for key, name in zip(TOOLS, ("baseline", "moon", "binaryen")):
                checked_hash(item["sha256"][name])
                b = size(item[name + "_bytes"])
                detail = item[name + "_detail"]
                require(b == detail["bytes"] == 8 + sum(detail["sections"].values()), "external bytes")
                row[key] = b, median(item["samples_ms"][name], item[name + "_ms"])
                if p == "-O2":
                    hot_pins[item["input"], key] = (b, checked_hash(item["sha256"][name]))
            require(item["sha256"]["moon"] == item["sha256"]["baseline"], "external Core drift")
            external.append(row)
            if item["input"] in SHA256:
                rows.append(row)
        summary[p] = {"fixed16": core_totals(rows), "external8": core_totals(external)}
    return summary, hot_pins


def hot_summary(hot, pins):
    expected = {"moon-cel-gc": "moon_cel_arena_gc.wasm", "moonflac": "browser.wasm",
                "cutoff": "recalc.wasm", "MoonJLS": "moonjls.wasm",
                "kernel-wasmgc": "moonbit-kernel-wasmgc.wasm",
                "self-lib-wasmgc": "moonbit-self-lib-wasmgc.wasm"}
    dimensions((x["name"] for x in hot["results"]), expected)
    require(hot["preset"] == "-O2" and hot["warmups"] ==
            {"processes": 6, "hot": 72, "timed": 72, "balanced": True}, "hot protocol")
    rows = {}
    for item in hot["results"]:
        name = item["name"]
        file = expected[name]
        require(file == item["file"] and item["sha256"] == (FIXED | EXTERNAL)[file], "hot input")
        dimensions(item["variants"], TOOLS)
        row = rows[name] = {}
        for tool, data in item["variants"].items():
            require(pins[file, tool] == (data["bytes"], data["sha256"]), "hot output differs")
            samples = data["samples"]
            require(all(len(group) == 72 for group in samples), "hot batch count")
            medians = [statistics.median(positive(v) for v in group) for group in samples]
            row[tool] = round(median(medians, data["hot_ms"], 6), 6)
        row["vs_w25_pct"] = round(100 * (row["moon"] / row["baseline"] - 1), 3)
    return {"preset": hot["preset"], "protocol": hot["warmups"], "batch_ms": rows}


def observations(outputs):
    # Independent expected values also reject an equally wrong result on every variant.
    vector = [-2147483606, -31, 42, 43, 84, -2147483607]
    fib = [0, 1, 55, 75025]
    text = "🚀🚀🚀 𠈄𓀀"
    expected = {
        "arithmetic": vector, "gc-nested": vector, "linear": fib, "minimal": [42],
        "interfaces": [42, 1], "qualified": [17], "nested": [7], "adder": [42, 1],
        "self-gc": [fib, [14502, 14919, 14920, 15015, 15181]],
        "pair-gc": [[252, 1252355553], [448, 2047893566], [938, 1617396957], [2016, -471098409]],
        "abi": {"ok": {"x": -4, "y": 11}, "err": 15, "post": 2, "trap": "unreachable"},
        "resources": {"values": [10, 7, 10, 21, 5, 6, 11], "drops": [1, 1, 2, 4]},
        "lists": [[0, 255], [], ["hello,", "world!"], text], "strings": ["", text, "a\0月"],
        **{k: {"shimTrap": "unreachable"} for k in ("wasi-cli", "moon-tla", "moon-zk")},
    }
    callbacks = {"qualified": [["now", [], 17]],
                 "abi": [["adjust", [x], x + 3] for x in (-7, 8, 12, 0)],
                 "strings": [["takeBasic", ["latin utf16"], None], ["returnUnicode", [], text]]}
    for name, entry in outputs.items():
        require(canonical(entry["output"]) == canonical(
            {"result": expected[name], "log": callbacks.get(name, [])}), f"{name}: unexpected execution")


def validate_oracle(oracle):
    verified = PROBES | {"linear", "self-gc", "wasi-cli"} | PINS.keys()
    dimensions(oracle["runtime"], verified)
    dimensions((r["fixture"] for r in oracle["rejected"]), {
        "invalid-core", "truncated-header", "truncated-payload", "oversized-section",
        "invalid-section-id", "invalid-utf8-name", "trailing-type-entry", "invalid-function-type",
        "invalid-index", "nested-truncated-header"})
    require(all(x["ok"] is False and x["error"] for x in oracle["rejected"]), "invalid negative")
    observations(oracle["runtime"])
    positive = unique((r["fixture"].removesuffix(".component"), r) for r in oracle["valid"])
    dimensions(positive, verified)
    for name, r in positive.items():
        hashes = oracle["runtime"][name]["hashes"]
        dimensions(hashes, {"original", *PRESETS})
        dimensions(r["optimization"], PRESETS)
        checked_hash(hashes["original"])
        if name in PINS:
            require(hashes["original"] == PINS[name], "wrong oracle input")
        require(len(r["core_modules"]) == size(r["valid_core_modules"]), "invalid core count")
        for p, detail in r["optimization"].items():
            require(checked_hash(detail["sha256"]) == hashes[p] and
                    detail["before_bytes"] == r["bytes"] and
                    r["bytes"] - size(detail["after_bytes"]) == detail["saved_bytes"] >= 0,
                    "component oracle mismatch")
    return verified


def components(oracle, bench, repeats=3, *, baseline=False):
    methods = ["moon", "baseline", "split"] if baseline else ["moon", "split"]
    verified = validate_oracle(oracle)
    dimensions(bench["runtime"], SIX | PINS.keys())
    observations(bench["runtime"])
    require(bench["inputs"] == {n: h for n, h in FIXED.items() if not n.startswith("moon-pprof")},
            "component core pins")
    summary = {"upstream_revision": REV, "license": "Apache-2.0 WITH LLVM-exception",
               "license_sha256": LICENSE, "rejected": len(oracle["rejected"]),
               "probes": {k: oracle["runtime"][k] for k in sorted(PROBES)}}
    for group, keys, aggregate in (("results", SIX, "totals"), ("upstream", PINS, "upstream_totals")):
        rows = bench[group]
        dimensions(rows, keys)
        output = summary[group] = {}
        for n, row in rows.items():
            executed = bench["runtime"][n]
            hashes = {"original": checked_hash(row["sha256"])}
            if n in PINS:
                require(PINS[n] == hashes["original"], "wrong upstream binary")
            require(size(row["bytes"]) >= size(row["stripped"]) and row["direct"]["exit"] != 0
                    and "wasm component" in row["direct"]["stderr"].lower(),
                    "invalid input or direct mode")
            item = output[n] = {"bytes": row["bytes"], "stripped": row["stripped"],
                                "output_sha256": checksum(executed["output"]), **executed}
            dimensions((k for k in row if k.startswith("-")), PRESETS)
            for p in PRESETS:
                pair = row[p]
                dimensions(pair, (*methods, "orders"))
                orders = pair["orders"]
                require(len(orders) == repeats + 1, "component sample count")
                dimensions(orders[0], methods)
                require(all(a[1:] + a[:1] == b for a, b in zip(orders, orders[1:])), "component rotation")
                item[p] = {}
                for tool in methods:
                    detail = pair[tool]
                    hashes[tool + p] = checked_hash(detail["sha256"])
                    require(size(detail["bytes"]) >= size(detail["stripped"]), "bad net size")
                    ms = median(detail["samples_ms"], detail["median_ms"], repeats)
                    item[p][tool] = {"bytes": detail["bytes"], "stripped": detail["stripped"],
                                     "median_ms": round(ms, 4)}
                    positive(detail["first_ms"])
                    if tool != "split":
                        rep = detail["report"]
                        require(rep["before_bytes"] == row["bytes"] and rep["after_bytes"] == detail["bytes"]
                                and rep["after_bytes"] <= row["bytes"] and
                                rep["saved_bytes"] == row["bytes"] - detail["bytes"], "benchmark byte mismatch")
            require(hashes == executed["hashes"], "unexecuted or changed output")
            if n in verified:
                require(oracle["runtime"][n]["hashes"] ==
                        {"original": hashes["original"], **{p: hashes["moon" + p] for p in PRESETS}},
                        "oracle and benchmark inputs or outputs differ")
        totals = summarize(rows, methods)
        require(totals == bench[aggregate], "component totals mismatch")
        summary[aggregate] = totals
    return summary


def pooled_six(first, balanced, historical):
    """Descriptive only: preserve the separate rotation protocols in the receipt."""
    summary = {}
    for preset in PRESETS:
        summary[preset] = {}
        for tool in ("moon", "split"):
            rows = {}
            for name in sorted(SIX):
                samples = []
                for report, count in ((first, 3), (balanced, 6), (historical, 3)):
                    group = report["results"][name][preset][tool]["samples_ms"]
                    require(len(group) == count, "incomplete timing series")
                    samples.extend(positive(x) for x in group)
                rows[name] = statistics.median(samples)
            summary[preset][tool] = {"per_file_median_ms": rows, "sum_ms": sum(rows.values())}
    return summary


def gates(log):
    results = {}
    for name in ("info", "fmt", "build", "web", "array", "oracle", "property", "interp", "spec", "wat"):
        require(re.findall(rf"^{name} (\d+)$", log, re.M) == ["0"], f"{name} did not pass")
    for target in ("wasm", "wasm-gc"):
        for label in ("gc", "kernel", "gc-valid", "kernel-valid"):
            require(log.splitlines().count(f"{label} {target} 0") == 1, f"{label} {target}")
    for target in TARGETS:
        require(re.findall(rf"^check {target} (\d+)$", log, re.M) == ["0"], f"{target} check")
        results[target] = {}
        for kind in ("test", "whitebox"):
            matches = re.findall(r"^Total tests: (\d+), passed: (\d+), failed: 0\.\n"
                                 + rf"{kind} {target} 0$", log, re.M)
            require(len(matches) == 1 and matches[0][0] == matches[0][1], f"{target} {kind}")
            count = int(matches[0][0])
            minimum = 216 if target == "native" else 215
            require(count == 4 if kind == "whitebox" else count >= minimum, "incomplete tests")
            results[target][kind] = count
    smoke = re.findall(r"^WEB_SMOKE_OK (\w+)", log, re.M)
    dimensions(smoke, ("component", "kernel_wasm", "kernel_wasmgc", "self_lib_wasmgc", "self_cli_wasm"))
    dimensions(re.findall(r"^\[ORACLE OK\] (\S+)", log, re.M),
               {n for n in FIXED if n.startswith("moonbit-")})
    dimensions(re.findall(r"^(\w+): 32/32 V8 reads matched$", log, re.M),
               ("i8", "i16", "i32", "i64", "f32", "f64"))
    return {"targets": results, "web_smoke": len(smoke), "oracle": 4, "array_reads": 192}


def check_regression_tools(reports, spec_text, cli, wt, spec_tool, node):
    require(spec_tool.startswith("wasm-tools 1.264.0 "), "wrong spec wasm-tools")
    summary = unique(re.findall(r"^- (cli_sha256|wasm_tools|spec_rev|node): (.*)$", spec_text, re.M))
    for name in ("validate-spec", "wat-spec", "interp", "property", "spec-summary"):
        report = summary if name == "spec-summary" else reports[name]
        require(report.get("cli_sha256") == cli, f"{name}: CLI hash mismatch")
        expected_tool = wt if name == "property" else spec_tool
        require(report.get("wasm_tools") == expected_tool, f"{name}: wasm-tools mismatch")
        if name != "property":
            require(report.get("spec_rev") == PIN, f"{name}: spec revision mismatch")
        if name != "validate-spec":
            require(report.get("node") == node, f"{name}: Node mismatch")


def regression(reports, spec_text):
    validation, wat, interp, prop = (reports[n] for n in ("validate-spec", "wat-spec", "interp", "property"))
    require(validation["spec"] == wat["spec"] == interp["spec_snapshot"] == PIN, "spec revision")
    names = set()
    for report in (validation, wat, interp):
        suites = [s["suite"] for s in report["suites"]]
        require(len(suites) == len(set(suites)) == 266, "incomplete spec suites")
        if names:
            dimensions(suites, names)
        names = set(suites)
    statuses = Counter(c["status"] for s in validation["suites"] for c in s["cases"])
    require(dict(statuses) == validation["totals"] == {
        "accepted": 2555, "assert_invalid": 2764, "assert_malformed": 712, "text_only": 1287,
        "known_oracle_difference": 4, "conversion_skip": 12}, "validation totals")
    stages = {key: Counter() for key in ("A", "B", "C", "source")}
    for s in wat["suites"]:
        for entry in s["entries"]:
            stages[entry["path"]][entry["status"]] += 1
    require(stages == wat["totals"] == {"A": {"pass": 2555}, "B": {"pass": 2453, "skip": 5},
                                      "C": {"pass": 1291}, "source": {"skip": 12}}, "WAT totals")
    stats = interp["spec"]
    require(not interp["missing_suites"] and stats["failed"] == 0 and
            not any(s["failures"] for s in interp["suites"]) and
            stats["skipped"] == sum(len(s["skips"]) for s in interp["suites"]) == 70 and
            stats["passed"] == stats["spec_and_node"] + stats["spec_only"] == 58007 and
            stats["passed"] == sum(s["counts"].get(k, 0) for s in interp["suites"]
                                   for k in ("spec_and_node", "spec_only")), "interpreter totals")
    dimensions(interp["synthetic"], ("core", "multivalue", "gc"))
    require(all(len(group) == 180 and all(x["calls"] == 16 for x in group)
                for group in interp["synthetic"].values()) and
            [x["calls"] for x in interp["real"]] == [32, 32, 5], "interpreter probes")
    variants = (*PRESETS, "-Os")
    require(prop["failure"] is None and prop["cases_per_profile"] == 1250 and prop["start_seed"] == 0
            and prop["modules"] == dict.fromkeys(("core", "multivalue", "gc", "simd"), 1250)
            and prop["wat_roundtrips"] == 500 and prop["three_way_validated"] ==
            {**dict.fromkeys(("input", *variants), 5000), "wat": 500}, "property coverage")
    calls = prop["baseline_calls"]
    require(calls == {"returns": 74942, "traps": 5058} and prop["equivalent_calls"] ==
            {**dict.fromkeys(variants, calls), "wat": {"returns": 7435, "traps": 565}}, "property mismatch")
    runtime = re.search(r"(\d+) returns, (\d+) traps .*?, (\d+) link failures, (\d+) skipped", spec_text)
    require("114/114 processed, 0 skipped" in spec_text and runtime and
            runtime.groups() == ("17093", "709", "150", "9"), "spec execution incomplete")
    return {"spec_rev": PIN, "suites": len(names), "validation": validation["totals"],
            "spec_execution": dict(zip(("returns", "traps", "link_failures", "skipped"), map(int, runtime.groups()))),
            "wat": wat["totals"], "interpreter": stats,
            "synthetic_calls": sum(x["calls"] for group in interp["synthetic"].values() for x in group),
            "fixture_calls": sum(x["calls"] for x in interp["real"]), "property": prop}


def source_commit():
    def git(*args):
        return run(["git", *args]).stdout.strip()

    paths = ["--", ".", ":(exclude)docs/verification-receipt.json"]
    require(not git("status", "--porcelain", *paths), "commit source changes first")
    source = git("log", "-1", "--format=%H", *paths)
    require(re.fullmatch("[0-9a-f]{40}", source), "missing source commit")
    require(run(["git", "merge-base", "--is-ancestor", source, "HEAD"], check=False).returncode == 0,
            "source is not an ancestor of HEAD")
    require(not git("diff", "--name-only", source, "HEAD", *paths), "source tree drift")
    return source


def moon_versions(lines):
    versions = unique((match[1], match[0]) for line in lines
                      if (match := re.match(r"^(moon|moonc) \S+ \([^()\r\n]+\)(?=\s|$)", line)))
    dimensions(versions, ("moon", "moonc"))
    return versions


def wasmtime_matrix(report):
    require(report["wasmtime"].split()[:2] == ["wasmtime", wasi.VERSION] and
            report["adapter_sha256"] == wasi.ADAPTER, "wrong Wasmtime or adapter")
    require(report.get("upstream") == wasi.SOURCE, "wrong guest revision, license or binary")
    rows = report["results"]
    dimensions(rows, {*wasi.CASES, wasi.LEGACY})
    summary = {}
    for name, variants in rows.items():
        dimensions(variants, wasi.VARIANTS)
        expected = ({"trap": "unreachable", "exit_code": wasi.TRAP_EXIT} if name == wasi.LEGACY else
                    {c.name: wasi.expected(name, c) for c in wasi.CASES[name]})
        summary[name] = {"observed": expected, "variants": {}}
        for key, row in variants.items():
            dimensions(row["validated"], ("component validate", "validate", "wasm-tools", "V8"))
            require(canonical(row["observed"]) == canonical(expected), f"{name}/{key} execution")
            if key.startswith("moon"):
                require(row["bytes"] <= variants["baseline"]["bytes"], "command grew")
            summary[name]["variants"][key] = {"bytes": size(row["bytes"]),
                                              "sha256": checked_hash(row["sha256"])}
    return summary


def comparison(report, reports, commands):
    inputs = report["inputs"]
    groups = {"fixed": FIXED, "external": EXTERNAL, "historical": SIX, "upstream": PINS,
              "command": wasi.CASES, "control": PROBES}
    dimensions(inputs, {n for names in groups.values() for n in names})
    ext = {(r["input"], r["preset"]): r for r in reports["external"]["rows"]}
    totals = {}
    for group, names in groups.items():
        modes = compare.MODES + (compare.BINARYEN if group in ("fixed", "external") else ())
        totals[group] = {}
        for name in names:
            item = inputs[name]
            require(item["group"] == group, "unexpected input group")
            size(item["bytes"])
            rows = item["outputs"]
            keep = name in reports["external"]["keep_custom"]
            dimensions(rows, modes + (("moon-O2-keep-custom", "moon-Oz-keep-custom") if keep else ()))
            for mode, row in rows.items():
                if "bytes" in row:
                    size(row["bytes"])
                    checked_hash(row["sha256"])
                    require(type(row["runtime"]) is bool and
                            (row["validation"]["exit"] == 0 or row["validation"]["error"]) and
                            (row["runtime"] or row["runtime_error"]), "unchecked output")
                else:
                    require(row["build"]["error"] and "runtime" not in row, "missing build outcome")
                if mode.startswith("moon-"):
                    require(compare.passed(row), f"{name}/{mode} failed")
            for p in ("-O2", "-Oz"):
                moon = rows["moon" + p + ("-keep-custom" if keep else "")]
                if group == "fixed":
                    original = FIXED[name]
                    expected = reports[p[1:]]["results"][name]["current"]["sha256"]
                elif group == "external":
                    original = EXTERNAL[name]
                    expected = ext[name, p]["sha256"]["moon"]
                    if keep:
                        require(moon["notice_preserved"] is True, "license changed")
                elif group == "command":
                    variants = commands[name]["variants"]
                    original = variants["baseline"]["sha256"]
                    expected = variants["moon" + p]["sha256"]
                    require(moon["cases"] == commands[name]["observed"], "command replay mismatch")
                elif group == "control":
                    hashes = reports["component"]["runtime"][name]["hashes"]
                    original, expected = hashes["original"], hashes[p]
                else:
                    hashes = reports["benchmark"]["runtime"][name]["hashes"]
                    original, expected = hashes["original"], hashes["moon" + p]
                require(item["sha256"] == original and moon["sha256"] == expected,
                        f"{name}/{p} input or output drift")
        for mode in modes:
            cells = [inputs[n]["outputs"][mode] for n in names]
            ok = [cell for cell in cells if compare.passed(cell)]
            totals[group][mode] = {
                "attempts": len(cells), "emitted": sum("bytes" in c for c in cells),
                "valid": sum(c.get("validation", {}).get("exit") == 0 for c in cells),
                "matched": len(ok), "matched_bytes": sum(c["bytes"] for c in ok)}
    return totals


def single_cli(current, reports):
    checked_hash(current)
    for name, row in reports.items():
        require(row.get("cli_sha256") == current, f"{name}: CLI hash mismatch")


def check_linux(native, linux):
    require(native["platform"] == "Windows" and linux["platform"] == "Linux" and
            linux["wasmtime"] == native["wasmtime"], "wrong replay platform or version")
    dimensions(linux["results"], native["results"])
    for name, group in native["results"].items():
        rows = linux["results"][name]
        dimensions(rows, group)
        for key, row in group.items():
            expected = row["observed"] if name != wasi.LEGACY else {"trap": "unreachable", "exit_code": 134}
            require(rows[key] == {"sha256": row["sha256"], "observed": expected}, "Linux replay differs")


def reference_summary(report, commands, bench, directory):
    require(report["version"] == "wasm 3.0.0 reference interpreter" and report["spec_rev"] == PIN,
            "wrong reference interpreter")
    checked_hash(report["interpreter_sha256"])
    results = report["results"]
    dimensions(results, {*commands, "linear"})
    count = 0
    for name, rows in results.items():
        expected = (bench["runtime"][name]["hashes"] if name == "linear" else
                    {k: r["sha256"] for k, r in commands[name]["variants"].items()})
        dimensions(rows, expected)
        for key, row in rows.items():
            path = directory / f"{name}-{key}.wasm"
            require(row["sha256"] == expected[key] == digest(path) and row["cores"] and
                    row["cores"] == list(profile(path.read_bytes())["cores"].values()), "unverified core")
            count += len(row["cores"])
    return {**{k: v for k, v in report.items() if k != "results"},
            "cores": count, "linear_assertions": 4 * len(results["linear"])}


def wasi_summary(native, directory):
    summary = {}
    methods = ["moon", "w25", "split"]
    dimensions(native["timings"], wasi.CASES)
    for name, rows in native["timings"].items():
        dimensions(rows, PRESETS)
        summary[name] = {}
        for j, p in enumerate(PRESETS):
            pair = rows[p]
            dimensions(pair, [*methods, "orders"])
            expected = [methods[i:] + methods[:i] for i in ((j + n) % 3 for n in range(4))]
            require(pair["orders"] == expected, "WASI rotation order")
            out = summary[name][p] = {}
            for tool in methods:
                key = tool + p
                path = directory / f"{name}-{key}.wasm"
                row = pair[tool]
                sha, b = digest(path), path.stat().st_size
                require(row["profile"] == profile(path.read_bytes()) and
                        row["bytes"] == b and row["sha256"] == sha, "incorrect WASI attribution")
                if tool != "w25":
                    executed = native["results"][name][key]
                    require(executed["bytes"] == b and executed["sha256"] == sha, "untested WASI timing")
                out[tool] = {"bytes": b, "sha256": sha, "without_custom": row["profile"]["without_custom"],
                             "median_ms": round(median(row["samples_ms"], row["median_ms"]), 4)}
            require(out["moon"]["bytes"] <= out["w25"]["bytes"] and
                    out["moon"]["without_custom"] == out["w25"]["without_custom"] and
                    pair["moon"]["profile"]["cores"] == pair["w25"]["profile"]["cores"] and
                    (p != "-O1" or out["moon"]["sha256"] == out["w25"]["sha256"]), "WASI ablation")
    return summary


def generate(source):
    paths = {k: OUT / "w26" / (k + ".json") for k in ("fixed", "external", "O1", "O2", "Oz", "hot")}
    paths.update({k: OUT / (k + "-results.json")
                  for k in ("component", "validate-spec", "wat-spec", "interp", "property")})
    paths["ci-wasi"] = OUT / "w26/ci-wasi.json"
    paths["benchmark"] = OUT / "w26/balanced-components.json"
    paths["historical"] = OUT / "w26/three-way.json"
    paths["ci"] = OUT / "w26/ci-component.json"
    paths["first"] = OUT / "component-benchmark.json"
    reports = {k: read(path) for k, path in paths.items()}
    paths["gates"] = OUT / "w26/gates.log"
    paths["spec"] = OUT / "spec-summary.md"
    hot, bench, oracle = (reports[k] for k in ("hot", "benchmark", "component"))
    release = ROOT / "_build/native/release/build/cmd/main"
    current = digest(next(p for p in (release / "main.exe", release / "main") if p.is_file()))
    cli = current
    single_cli(cli, {k: reports[k] for k in ("fixed", "external", "benchmark", "first", "historical",
                                              "ci", "component", "ci-wasi", "hot")})
    require(hot["baseline_sha256"] == reports["external"]["baseline_sha256"], "W25 CLI hash mismatch")
    binaryen = run(["wasm-opt", "--version"]).stdout.strip()
    require(re.match(r"wasm-opt version 133\b", binaryen) and bench["binaryen"] == hot["binaryen"] == binaryen,
            "wrong Binaryen")
    require(bench["flags"] == hot["flags"] == reports["external"]["binaryen_flags"],
            "inconsistent Binaryen feature flags")
    node = run(["node", "-v"]).stdout.strip()
    environment = {"node": node, "jco": JCO, "jco_lock_sha256": digest(ROOT / "demo/jco/package-lock.json")}
    require(oracle["environment"] == bench["environment"] == environment and
            node == hot["node"] == reports["external"]["node"] == reports["fixed"]["environment"]["node"], "runtime version mismatch")
    wt = run(["wasm-tools", "--version"]).stdout.strip()
    require(wt == oracle["wasm_tools"] == bench["wasm_tools"] == reports["external"]["wasm_tools"] ==
            reports["fixed"]["environment"]["wasm_tools"],
            "wasm-tools mismatch")
    spec_tool = reports["ci"]["wasm_tools"]
    spec_text = paths["spec"].read_text(encoding="utf-8")
    check_regression_tools(reports, spec_text, cli, wt, spec_tool, node)
    versions = moon_versions(run(["moon", "version", "--all"]).stdout.splitlines())
    sizes, pins = core(reports, cli, binaryen)
    require([sizes[p]["external8"]["wins"] for p in PRESETS] == [7, 8, 8] and
            [sizes[p]["fixed16"]["moon"]["bytes"] for p in PRESETS] == [4661429, 4344394, 3915238],
            "W23 Core baseline differs")
    first = reports["first"]
    require(all(first[k] == bench[k] for k in
                ("cli_sha256", "environment", "binaryen", "flags", "wasm_tools", "runtime")), "changed between runs")
    initial = components(oracle, first)
    balanced = components(oracle, bench, 6)
    historical = reports["historical"]
    require(historical["baseline_sha256"] == hot["baseline_sha256"] and
            all(historical[k] == bench[k] for k in ("cli_sha256", "environment", "binaryen", "flags", "wasm_tools")),
            "W25 rotation provenance")
    reference = components(oracle, historical, baseline=True)
    require([reference["totals"][p]["baseline"]["bytes"] for p in PRESETS] ==
            [1914408, 1776407, 1568208], "W25 component sizes differ")
    for name, entry in bench["runtime"].items():
        hashes = historical["runtime"][name]["hashes"]
        require(all(hashes[k] == v for k, v in entry["hashes"].items()), "rotation output differs")
    for group in ("results", "upstream"):
        for row in historical[group].values():
            for p in PRESETS:
                moon, old = row[p]["moon"], row[p]["baseline"]
                require(moon["bytes"] <= old["bytes"] and moon["stripped"] == old["stripped"]
                        and (p != "-O1" or moon["sha256"] == old["sha256"]), "component regression")
    balanced["w25_rotation"] = {k: reference[k] for k in ("totals", "upstream_totals")}
    ci = reports["ci"]
    validate_oracle(ci)
    require(ci["environment"] == environment and
            ci["cli_sha256"] == cli and ci["runtime"].keys() == oracle["runtime"].keys() and
            all(x["output"] == oracle["runtime"][k]["output"] and
                x["hashes"].keys() == {"original", *PRESETS} for k, x in ci["runtime"].items()),
            "CI-version execution differs")
    balanced["execution"] = {
        "oracle_per_wasm_tools_version": sum(len(x["hashes"]) for x in oracle["runtime"].values()),
        "two_tool_benchmark": sum(len(x["hashes"]) for x in bench["runtime"].values()),
        "three_tool_benchmark": sum(len(x["hashes"]) for x in historical["runtime"].values()),
        "matched": ["result", "trap", "callback_order_arguments_and_returns", "resource_drops"],
        "shim_traps": sorted(n for n, x in bench["runtime"].items()
                             if x["output"]["result"] == {"shimTrap": "unreachable"}),
    }
    balanced["pooled_six_12_samples"] = pooled_six(first, bench, historical)
    balanced["repeats"] = 6
    balanced["initial_3_repeats"] = {k: initial[k] for k in ("totals", "upstream_totals")}
    paths.update(wasmtime=OUT / "wasmtime-results.json", comparison=compare.REPORT,
                 linux=OUT / "w26/linux.json", reference=OUT / "w26/reference.json")
    evidence = {p.relative_to(OUT).as_posix(): digest(p) for p in paths.values()}
    require(paths["gates"].read_text(encoding="utf-8").splitlines().count("cli_sha256 " + cli) == 1,
            "wrong gate executable")
    native, measured = read(paths["wasmtime"]), read(paths["comparison"])
    tools = measured["tools"]
    for k, value in {"cli_sha256": current, "wasm_tools": wt, "binaryen": binaryen,
                     "flags": bench["flags"], "wasmtime": native["wasmtime"],
                     "adapter_sha256": wasi.ADAPTER}.items():
        require(native[k] == tools[k] == value, f"inconsistent W26 {k}")
    require(tools["wite_commit"] == compare.REV and moon_versions(tools["moon"]) == versions
            and all(tools[k] == v for k, v in environment.items()), "comparison tools")
    require(native["baseline_sha256"] == hot["baseline_sha256"] != cli and
            tools["upstream"] == wasi.SOURCE, "WASI provenance")
    commands = wasmtime_matrix(native)
    ci_native = reports["ci-wasi"]
    require(ci_native["wasm_tools"] == spec_tool and
            all(native[k] == ci_native[k] for k in ("flags", "wasmtime", "binaryen", "platform")),
            "CI Wasmtime tool versions")
    wasmtime_matrix(ci_native)
    linux = read(paths["linux"])
    check_linux(native, linux)
    timed = wasi_summary(native, OUT / "w26/saved")
    require(markdown(native["timings"]) == (ROOT / "docs/wasi-sections.md").read_text(encoding="utf-8"),
            "stale WASI section table")
    interpreter = reference_summary(read(paths["reference"]), commands, bench, OUT / "w26/saved")
    legacy = commands[wasi.LEGACY]["variants"]
    for key, sha in bench["runtime"][wasi.LEGACY]["hashes"].items():
        require(legacy["baseline" if key == "original" else key]["sha256"] == sha,
                "historical shim drift")
    require(canonical(compare.public_report(measured)) == canonical(read(ROOT / "docs/wite-results.json")),
            "published comparison differs")
    require(compare.markdown(measured["inputs"]) in
            (ROOT / "docs/wite-comparison.md").read_text(encoding="utf-8"), "stale comparison table")
    return {
        "schema": 3, "source_commit": source,
        "reference_interpreter": interpreter,
        "wasi_wasmtime": {"version": native["wasmtime"], "adapter_sha256": wasi.ADAPTER,
                          "upstream": wasi.SOURCE, "hosts": [native["platform"], linux["platform"]],
                          "cases_per_host": sum(map(len, wasi.CASES.values())) * len(wasi.VARIANTS),
                          "timings": timed, "results": commands},
        "wite": {"commit": compare.REV, "js_sha256": checked_hash(tools["wite_js_sha256"]),
                 "groups": comparison(measured, reports, commands)},
        "tools": {**versions, **environment, "wasm_tools": wt, "spec_wasm_tools": spec_tool,
                  "binaryen": binaryen, "binaryen_flags": bench["flags"], "v8": hot["v8"],
                  "cpu": hot["cpu"], "cli_sha256": current,
                  "w25_cli_sha256": hot["baseline_sha256"]},
        "core": sizes, "hot": hot_summary(hot, pins),
        "fixed_runtime": {tool: sum(r["runtime_equivalent"] for r in reports["fixed"]["results"]
                                    if r["optimizer"] == tool) for tool in ("MoonBit", "Binaryen")},
        "components": balanced,
        "tests": gates(paths["gates"].read_text(encoding="utf-8")),
        "regression": regression(reports, spec_text),
        "evidence_sha256": evidence,
    }


def check(receipt, expected):
    dimensions(receipt, ("payload", "payload_sha256"))
    require(checksum(receipt["payload"]) == receipt["payload_sha256"], "payload digest mismatch")
    require(canonical(receipt["payload"]) == canonical(expected), "receipt does not match local evidence")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Require and replay all local reports")
    args = parser.parse_args()
    payload = generate(source_commit())
    receipt = {"payload": payload, "payload_sha256": checksum(payload)}
    if args.check:
        check(read(RECEIPT), payload)
    else:
        RECEIPT.write_text(json.dumps(receipt, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print("verified" if args.check else "generated", RECEIPT, receipt["payload_sha256"])


if __name__ == "__main__":
    main()
