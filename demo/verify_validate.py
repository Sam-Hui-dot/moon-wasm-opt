"""Compare the native MoonBit validator and wasm-tools on official WAST cases."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from verify_oracle import OUT, find_cli_cmd, run

VALID = {"module", "module_definition", "assert_uninstantiable", "assert_unlinkable"}
NEGATIVE = {"assert_invalid", "assert_malformed"}


# Reviewed parser differences on the snapshot pinned by CI. Any new case
# without a binary (except malformed quoted WAT) fails the gate.
LEGACY_WAST_LIMITS = {
    "rethrow.wast": {3, 95},
    "throw.wast": {3},
    "try_catch.wast": {10, 225, 264, 266, 268, 270, 275},
    "try_delegate.wast": {3, 241},
}


def known_conversion_skip(suite, line, error):
    prefix = "legacy/exceptions/core/"
    return (
        suite.startswith(prefix)
        and line in LEGACY_WAST_LIMITS.get(suite.removeprefix(prefix), set())
        and "unknown operator or unexpected token" in error
    )


def known_wat_difference(suite, entry, source):
    if source is None or entry["type"] != "assert_malformed":
        return None
    raw = source.read_bytes()
    if (
        suite == "core/utf8-invalid-encoding.wast"
        and entry["line"] == 211
        and rb"\u{1__F600}" in raw
    ):
        return "wasm-tools accepts consecutive underscores in a WAT Unicode escape"
    if (
        suite == "core/imports.wast"
        and entry["line"] in {744, 748, 752}
        and entry.get("assertion") == "import after tag"
        and b'(tag)' in raw
        and b'(import "" ""' in raw
    ):
        return "wasm-tools accepts import declarations after tags in WAT"
    return None


def diagnostics(result):
    return (result.stderr or result.stdout).strip()


def top_level_directives(raw):
    """Locate top-level directives without interpreting quoted WAT or binary strings."""
    i = 0
    line = 1
    start = 0
    start_line = 1
    depth = 0
    block_comment = 0
    quoted = False
    while i < len(raw):
        ch = raw[i]
        pair = raw[i:i + 2]
        if ch == 10:
            line += 1
        if block_comment:
            if pair == b"(;":
                block_comment += 1
                i += 2
                continue
            if pair == b";)":
                block_comment -= 1
                i += 2
                continue
        elif quoted:
            if ch == 92:
                if raw[i + 1:i + 2] == b"\n":
                    line += 1
                i += 2
                continue
            if ch == 34:
                quoted = False
        elif pair == b";;":
            end = raw.find(b"\n", i)
            i = len(raw) if end == -1 else end
            continue
        elif pair == b"(;":
            block_comment = 1
            i += 2
            continue
        elif ch == 34:
            quoted = True
        elif ch == 40:
            if depth == 0:
                start, start_line = i, line
            depth += 1
        elif ch == 41:
            depth -= 1
            if depth == 0:
                yield start_line, raw[start:i + 1]
            if depth < 0:
                raise ValueError(f"unexpected closing parenthesis at line {line}")
        i += 1
    if depth or block_comment or quoted:
        raise ValueError(f"incomplete top-level directive at line {start_line}")


def convert(wasm_tools, path, out):
    out.mkdir(parents=True, exist_ok=True)
    manifest = out / "manifest.json"
    result = run([
        wasm_tools, "json-from-wast", str(path), "--wasm-dir", str(out),
        "-o", str(manifest),
    ], check=False)
    if result.returncode == 0:
        return json.loads(manifest.read_text(encoding="utf-8"))["commands"], ""
    return None, diagnostics(result)


def directive_kind(source):
    head = re.match(rb"\(\s*([a-z_]+)", source)
    if not head:
        return None
    kind = head[1].decode()
    if kind == "module":
        form = re.match(rb"\(\s*module\s+(instance|definition)\b", source)
        if form:
            return f"module_{form[1].decode()}"
    if kind == "assert_trap" and re.match(rb"\(\s*assert_trap\s+\(\s*module\b", source):
        return "assert_uninstantiable"
    return kind


def load_cases(wasm_tools, suite, name, out, directives):
    commands, error = convert(wasm_tools, suite, out)
    if commands is not None:
        return [(case, out) for case in commands], [], None

    # A parser error in one assertion must not hide other modules in the suite.
    cases, skips = [], []
    for i, (line, kind, source) in enumerate(directives):
        if kind not in VALID | NEGATIVE:
            continue
        isolated = out / str(i)
        isolated.mkdir()
        path = isolated / suite.name
        path.write_bytes(source)
        commands, reason = convert(wasm_tools, path, isolated)
        if commands is None:
            skips.append({
                "line": line, "type": kind,
                "status": "conversion_skip" if known_conversion_skip(name, line, reason) else "failure",
                "reason": reason,
            })
        else:
            for case in commands:
                case["line"] += line - 1
                cases.append((case, isolated))
    return cases, skips, error


def evaluate(wasm_tools, cli, suite, command, directory, features):
    kind = command["type"]
    expected = kind in VALID
    entry = {"line": command["line"], "type": kind}
    if "text" in command:
        entry["assertion"] = command["text"]
    source = directory / command["filename"]
    validate = [wasm_tools, "validate"]
    if features:
        validate.extend(["--features", features])

    text_source = None
    if command.get("module_type") == "text" or source.suffix == ".wat":
        text_source = source
        binary = source.with_suffix(".parsed.wasm")
        parsed = run([wasm_tools, "parse", str(source), "-o", str(binary)], check=False)
        if parsed.returncode != 0:
            result = run([*validate, str(source)], check=False)
            entry.update(
                status="text_only" if kind == "assert_malformed" and result.returncode == 1 else "failure",
                reason="WAT parser emitted no binary",
                oracle_error=diagnostics(result) or diagnostics(parsed),
            )
            return entry
        source = binary
        entry["converted_text"] = True

    reference = run([*validate, str(source)], check=False)
    moon = run([*cli, "validate", str(source), "--format", "json"], check=False)
    entry.update(oracle_exit=reference.returncode, moon_exit=moon.returncode)
    if reference.returncode != 0:
        entry["oracle_error"] = diagnostics(reference)
    try:
        report = json.loads(moon.stdout)
    except json.JSONDecodeError:
        report = {}
    if not isinstance(report, dict):
        report = {}
    if moon.returncode == 1:
        entry["moon_error"] = report.get("error") or diagnostics(moon)

    moon_accepts = moon.returncode == 0
    oracle_accepts = reference.returncode == 0
    if (
        moon.returncode not in (0, 1)
        or reference.returncode not in (0, 1)
        or report.get("ok") is not moon_accepts
        or (not moon_accepts and not report.get("error"))
    ):
        entry.update(status="failure", reason="validator crashed or produced an invalid diagnostic",
                     output=diagnostics(moon))
    elif moon_accepts != oracle_accepts:
        entry.update(status="difference", reason="validator and wasm-tools disagree")
    elif moon_accepts != expected:
        reason = known_wat_difference(suite, entry, text_source) if moon_accepts else None
        if reason:
            entry.update(status="known_oracle_difference", reason=reason)
        else:
            entry.update(status="oracle_spec_difference", reason="both validators disagree with the assertion")
    else:
        entry["status"] = "accepted" if expected else kind
    return entry


def check_suite(wasm_tools, cli, spec_dir, suite, out, features):
    name = suite.relative_to(spec_dir / "test").as_posix()
    try:
        directives = [
            (line, directive_kind(source), source)
            for line, source in top_level_directives(suite.read_bytes())
        ]
        cases, entries, fallback = load_cases(wasm_tools, suite, name, out, directives)
    except (OSError, ValueError) as err:
        return {"suite": name, "whole_suite_conversion_error": None, "cases": [{
            "line": 1, "type": "suite", "status": "failure", "reason": str(err),
        }]}
    for case, directory in cases:
        if case["type"] in VALID | NEGATIVE:
            if "filename" not in case:
                entries.append({
                    "line": case["line"], "type": case["type"], "status": "failure",
                    "reason": "expected a module filename in the WAST manifest",
                })
            else:
                entries.append(evaluate(wasm_tools, cli, name, case, directory, features))
    # The converter may report the nested module line for a multiline assertion.
    # Compare negative directive counts per suite independently of its line convention.
    source_counts = Counter(kind for _, kind, _ in directives if kind in NEGATIVE)
    output_counts = Counter(case["type"] for case in entries if case["type"] in NEGATIVE)
    for kind in sorted(NEGATIVE):
        if source_counts[kind] != output_counts[kind]:
            entries.append({
                "line": 1, "type": "suite", "status": "failure",
                "reason": f"{kind}: {source_counts[kind]} source directives, {output_counts[kind]} results",
            })
    entries.sort(key=lambda entry: entry["line"])
    return {
        "suite": name, "whole_suite_conversion_error": fallback,
        "negative_directives": dict(source_counts), "cases": entries,
    }


def verify(spec_dir, selected=None, jobs=4, features=None, executable=None):
    wasm_tools = shutil.which("wasm-tools")
    if not wasm_tools:
        raise SystemExit("wasm-tools is required")
    cli = [str(Path(executable).resolve())] if executable else find_cli_cmd()
    if cli[0] == "moon":
        raise SystemExit("Build the native release CLI before running the validation oracle")
    spec_dir = Path(spec_dir).resolve()
    test_dir = spec_dir / "test"
    suites = {p.relative_to(test_dir).as_posix(): p for p in sorted(test_dir.rglob("*.wast"))}
    if selected:
        missing = set(selected) - suites.keys()
        if missing:
            raise SystemExit(f"Unknown validation suites: {', '.join(sorted(missing))}")
        suites = {name: path for name, path in suites.items() if name in selected}
    if not suites:
        raise SystemExit(f"No WAST suites under {test_dir}")

    totals = Counter()
    source_totals = Counter()
    output = []
    with tempfile.TemporaryDirectory(prefix="moon-wasm-validate-", dir=OUT) as tmp:
        root = Path(tmp)
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            pending = [
                pool.submit(check_suite, wasm_tools, cli, spec_dir, path, root / str(i), features)
                for i, path in enumerate(suites.values())
            ]
            for i, task in enumerate(pending, 1):
                suite = task.result()
                output.append(suite)
                source_totals.update(suite.get("negative_directives", {}))
                totals.update(case["status"] for case in suite["cases"])
                for case in suite["cases"]:
                    if case["status"] not in {"accepted", "assert_invalid", "assert_malformed", "text_only"}:
                        detail = case.get("moon_error") or case.get("oracle_error") or case["reason"]
                        print(f"[{case['status']}] {suite['suite']}:{case['line']} {detail.splitlines()[0]}", flush=True)

                if i % 25 == 0 or i == len(pending):
                    print(f"[VALIDATE] {i}/{len(pending)} suites", flush=True)

    version = run([wasm_tools, "--version"]).stdout.strip()
    revision = subprocess.run(
        ["git", "-C", str(spec_dir), "rev-parse", "--show-toplevel"],
        capture_output=True, text=True, encoding="utf-8",
    )
    if revision.returncode == 0 and Path(revision.stdout.strip()).resolve() == spec_dir:
        snapshot = run(["git", "-C", str(spec_dir), "rev-parse", "HEAD"]).stdout.strip()
    else:
        snapshot = spec_dir.name
    report = {
        "spec": snapshot, "wasm_tools": version, "features": features or "default",
        "suites": output, "totals": dict(totals), "negative_directives": dict(source_totals),
    }
    prefix = "validate-spec-selected" if selected else "validate-spec"
    (OUT / f"{prefix}-results.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    lines = [
        "## WebAssembly spec static validation",
        "",
        f"- Spec snapshot: {snapshot}",
        f"- Oracle: {version} ({features or 'default'} features)",
        f"- Suites examined: {len(output)}",
        f"- Negative source directives: {source_totals['assert_invalid']} assert_invalid, {source_totals['assert_malformed']} assert_malformed",
        f"- Legal modules accepted by both: {totals['accepted']}",
        f"- assert_invalid rejected by both: {totals['assert_invalid']}",
        f"- assert_malformed rejected by both: {totals['assert_malformed']}",
        f"- Malformed quoted text rejected by the oracle before binary emission: {totals['text_only']}",
        f"- Reviewed WAST conversion skips: {totals['conversion_skip']}",
        f"- Validator disagreements: {totals['difference']}",
        f"- Matched binary rejections: {totals['assert_invalid'] + totals['assert_malformed']}",
        f"- Reviewed oracle/spec differences: {totals['known_oracle_difference']}",
        f"- Unreviewed agreements that contradict the spec assertion: {totals['oracle_spec_difference']}",
        f"- Harness/validator failures: {totals['failure']}",
        "",
        f"Every case and its diagnostics are in {prefix}-results.json.",
    ]
    summary = "\n".join(lines) + "\n"
    (OUT / f"{prefix}-summary.md").write_text(summary, encoding="utf-8")
    print(summary)
    return not any(totals[key] for key in ("difference", "oracle_spec_difference", "failure"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--spec-dir", type=Path, required=True)
    parser.add_argument("--suite", action="append", help="Suite relative to test/, e.g. core/gc/rec.wast")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--cli", type=Path, help="Path to a native MoonBit CLI build")
    parser.add_argument("--features", help="Override wasm-tools validation features")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    raise SystemExit(0 if verify(args.spec_dir, args.suite, args.jobs, args.features, args.cli) else 1)
