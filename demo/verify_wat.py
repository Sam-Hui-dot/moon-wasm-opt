"""Exercise the MoonBit WAT toolchain on the official WebAssembly WAST corpus."""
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
from verify_spec import NODE_HARNESS
from verify_validate import VALID, directive_kind, load_cases, top_level_directives

RUNTIME_SUITES = {
    "core/i32.wast", "core/f64.wast", "core/block.wast", "core/call.wast",
    "core/elem.wast", "core/gc/array.wast",
    "core/gc/struct.wast", "core/gc/i31.wast", "core/gc/ref_cast.wast",
}
FIELDS = {
    b"func", b"table", b"memory", b"global", b"tag", b"type", b"rec",
    b"export", b"import", b"start", b"elem", b"data",
}
MODULE = re.compile(rb"\(\s*module\b")
MODULE_FORM = re.compile(rb"\(\s*module(?:\s+(?:\$[^\s()]+|definition))*\s+(binary|quote)\b")
STAGES = ("A", "B", "C")


def result(cmd):
    try:
        proc = subprocess.run(cmd, capture_output=True, timeout=45)
        out = (proc.stderr or proc.stdout).decode("utf-8", errors="replace").strip()
        return proc.returncode, out
    except subprocess.TimeoutExpired:
        return -1, "command timed out"


def first_word(form):
    """Find the first keyword after annotations and comments in a WAST form."""
    pos = 1
    while pos < len(form):
        if form[pos] in b" \t\r\n":
            pos += 1
        elif form.startswith(b";;", pos):
            newline = form.find(b"\n", pos + 2)
            pos = len(form) if newline == -1 else newline + 1
        elif form.startswith(b"(;", pos):
            depth = 1
            pos += 2
            while depth and pos < len(form):
                pair = form[pos:pos + 2]
                if pair in (b"(;", b";)"):
                    depth += 1 if pair == b"(;" else -1
                    pos += 2
                else:
                    pos += 1
        elif form.startswith(b"(@", pos):
            # Add an enclosing close to make the annotation the first directive.
            annotation = next(top_level_directives(form[pos:-1]), None)
            if annotation is None:
                return None
            pos += len(annotation[1])
        else:
            word = re.match(rb"[a-z_]+", form[pos:])
            return (word[0], form[:pos].count(b"\n")) if word else None
    return None


def module_texts(raw, directives):
    """Return standalone raw module slices, with their WAST source positions."""
    heads = [first_word(form) for _, _, form in directives]
    if heads and all(head and head[0] in FIELDS for head in heads):
        yield 1, (1, directives[0][0]), raw
        return
    for (line, kind, form), head in zip(directives, heads):
        if head and head[0] == b"module" and kind is None:
            kind = "module"
        if kind not in VALID:
            continue
        node = form
        outer_line = line
        if kind in {"assert_unlinkable", "assert_uninstantiable"}:
            match = MODULE.search(node)
            if not match:
                raise ValueError(f"missing module in {kind} at line {line}")
            nested = next(top_level_directives(node[match.start():-1]), None)
            if not nested:
                raise ValueError(f"incomplete module at line {line}")
            line += node[:match.start()].count(b"\n")
            node = nested[1]
        if MODULE_FORM.match(node):
            continue
        if kind == "module_definition":
            node = re.sub(rb"(\(\s*module)\s+definition\b", rb"\1", node, count=1)
        first = first_word(node)
        keyword_line = line + (first[1] if first else 0)
        yield line, (line, outer_line, keyword_line), node


def verify_suite(tool, cli, spec, source, work, paths, harness, node):
    name = source.relative_to(spec / "test").as_posix()
    raw = source.read_bytes()
    directives = [
        (line, directive_kind(form), form) for line, form in top_level_directives(raw)
    ]
    orig_dir = work / "input"
    cases, conversion, _ = load_cases(tool, source, name, orig_dir, directives)
    entries = []
    excluded = [
        {"line": line, "directive": kind, "reason": "custom annotation test directive"}
        for line, kind, _ in directives if kind == "assert_malformed_custom"
    ]
    if "C" in paths:
        quoted = sum(
            1 for _, kind, form in directives
            if kind == "assert_malformed"
            and (match := MODULE_FORM.search(form))
            and match[1] == b"quote"
        )
        emitted = sum(
            1 for command, _ in cases
            if command["type"] == "assert_malformed" and command.get("module_type") == "text"
        )
        if quoted != emitted:
            entries.append({
                "path": "C", "line": 0, "status": "failure",
                "reason": f"{quoted} quoted WAT assertions in source, {emitted} in manifest",
            })
    for case in conversion:
        entries.append({
            **case, "path": "source",
            "status": "skip" if case["status"] == "conversion_skip" else "failure",
        })
    a_dir = work / "roundtrip"
    b_dir = work / "direct"
    a_dir.mkdir()
    b_dir.mkdir()
    manifest = []
    texts = list(module_texts(raw, directives)) if "B" in paths else []
    # Manifest order already accounts for binary and quoted modules. Match a
    # direct module to its runtime filename using the module source line.
    manifest_modules = []
    if "B" in paths:
        for command, directory in cases:
            if command["type"] in VALID and "filename" in command:
                manifest_modules.append((command, directory))
    direct_outputs = {}
    for i, (line, lines, raw_text) in enumerate(texts):
        wat = b_dir / f"source-{i}.wat"
        wasm = b_dir / f"source-{i}.wasm"
        ref = b_dir / f"source-{i}.ref.wasm"
        wat.write_bytes(raw_text)
        status, detail = result([tool, "parse", str(wat), "-o", str(ref)])
        entry = {"path": "B", "line": line}
        matches = [(cmd, directory) for cmd, directory in manifest_modules if cmd["line"] in lines]
        if status != 0 and "likely-confusing unicode character" in detail and len(matches) == 1:
            command, directory = matches[0]
            shutil.copyfile(directory / command["filename"], ref)
            entry["reference"] = "json-from-wast with confusing-Unicode allowance"
            status = 0
        if status != 0:
            reviewed = any(case["line"] == line and case["status"] == "conversion_skip" for case in conversion)
            entries.append({
                **entry, "status": "skip" if reviewed else "failure",
                "reason": f"wasm-tools parse: {detail}",
            })
            continue
        valid, detail = result([tool, "validate", str(ref)])
        if valid:
            entries.append({
                **entry, "status": "skip" if name.startswith("legacy/") else "failure",
                "reason": f"source binary rejected by wasm-tools: {detail}",
            })
            continue
        status, detail = result([*cli, "parse", str(wat), "--out", str(wasm), "--validate"])
        if not status:
            status, detail = result([tool, "validate", str(wasm)])
        if status:
            entries.append({**entry, "status": "failure", "reason": detail or f"exit {status}"})
            continue
        entries.append({**entry, "status": "pass"})
        if len(matches) == 1:
            direct_outputs[matches[0][0]["filename"]] = (wasm, ref)

    for command, directory in cases:
        kind = command["type"]
        if kind == "assert_malformed" and "C" in paths and command.get("module_type") == "text":
            file = directory / command["filename"]
            status, detail = result([*cli, "parse", str(file), "-o", str(work / "unexpected.wasm")])
            entries.append({
                "path": "C", "line": command["line"], "assertion": command.get("text"),
                "status": "pass" if status == 1 and re.search(r"WAT \d+:\d+:", detail) else "failure",
                "reason": detail or ("accepted malformed WAT" if status == 0 else f"exit {status}"),
            })
            continue
        if kind not in VALID:
            manifest.append(command)
            continue
        if "A" not in paths or "filename" not in command:
            continue
        file = directory / command["filename"]
        entry = {"path": "A", "line": command["line"]}
        if command.get("module_type") == "text":
            binary = file.with_suffix(".wasm")
            status, detail = result([tool, "parse", str(file), "-o", str(binary)])
            if status:
                entries.append({**entry, "status": "failure", "reason": detail})
                continue
            file = binary
        # The static oracle already checks source validation. Review known
        # retired proposal cases through the same default reference validator.
        if name.startswith("legacy/"):
            valid, detail = result([tool, "validate", str(file)])
            if valid:
                entries.append({**entry, "status": "skip", "reason": detail})
                continue
        output = a_dir / file.name
        wat = output.with_suffix(".wat")
        status, detail = result([*cli, "print", str(file), "--out", str(wat)])
        if not status:
            status, detail = result([*cli, "parse", str(wat), "--out", str(output)])
        if not status:
            status, detail = result([*cli, "validate", str(output), "--format", "json"])
        if not status:
            status, detail = result([tool, "validate", str(output)])
        if not status:
            status, detail = result([tool, "parse", str(wat), "-o", str(work / "printed.wasm")])
        if status:
            entries.append({**entry, "status": "failure", "reason": detail or f"exit {status}"})
        else:
            entries.append({**entry, "status": "pass"})
            manifest.append({**command, "filename": file.name})
    runtime, runtime_skips = {}, []
    if name in RUNTIME_SUITES and "A" in paths and "B" in paths:
        runtime_dir = work / "direct-runtime"
        runtime_dir.mkdir()
        ref_dir = work / "direct-reference"
        ref_dir.mkdir()
        manifest_file = work / "runtime.json"
        manifest_file.write_text(json.dumps({"commands": manifest}), encoding="utf-8")
        # The existing runtime harness checks returns, traps, links and
        # instantiation behavior with paired spectest imports.
        for path, candidates in (("A", a_dir), ("B", runtime_dir)):
            if path == "B":
                for filename, (output, ref) in direct_outputs.items():
                    shutil.copyfile(output, runtime_dir / filename)
                    shutil.copyfile(ref, ref_dir / filename)
                # Keep the other module definitions available for registered imports.
                for command in manifest:
                    if command["type"] in VALID and command["filename"] not in direct_outputs:
                        file = command["filename"]
                        shutil.copyfile(orig_dir / file, ref_dir / file)
                        runtime_skips.append({
                            "path": "B", "line": command["line"], "filename": file,
                            "reason": "no directly assembled raw text module for this runtime command",
                        })
            before = orig_dir if path == "A" else ref_dir
            status, detail = result([
                *node, str(harness), str(manifest_file), str(before), str(candidates), str(a_dir),
            ])
            if status:
                entries.append({"path": path, "line": 0, "status": "failure", "reason": detail})
            else:
                runtime[path] = json.loads(detail.splitlines()[-1])
    return {
        "suite": name, "entries": entries, "runtime": runtime,
        "runtime_module_skips": runtime_skips, "excluded_directives": excluded,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--spec-dir", type=Path, required=True)
    parser.add_argument("--suite", action="append", help="Relative to spec/test, e.g. core/block.wast")
    parser.add_argument("--path", choices=STAGES, action="append")
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    spec = args.spec_dir.resolve()
    suites = {
        file.relative_to(spec / "test").as_posix(): file
        for file in sorted((spec / "test").rglob("*.wast"))
    }
    if not suites or (args.suite and set(args.suite) - suites.keys()):
        parser.error("missing spec tests or unknown suite")
    cli, tool = find_cli_cmd(), shutil.which("wasm-tools")
    if not tool or cli[0] == "moon":
        parser.error("native release CLI and wasm-tools are required")
    selected = args.suite or suites.keys()
    paths = args.path or STAGES
    out = []
    with tempfile.TemporaryDirectory(prefix="wat-spec-", dir=OUT) as tmp:
        root = Path(tmp)
        harness = root / "runtime.js"
        harness.write_text(NODE_HARNESS, encoding="utf-8")
        node = ["node"]
        if "--experimental-wasm-exnref " in run(["node", "--v8-options"]).stdout:
            node.append("--experimental-wasm-exnref")
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            pending = [
                pool.submit(verify_suite, tool, cli, spec, suites[name], root / str(i), paths, harness, node)
                for i, name in enumerate(selected)
            ]
            for i, job in enumerate(pending, 1):
                suite = job.result()
                out.append(suite)
                for entry in suite["entries"]:
                    if entry["status"] != "pass":
                        print(
                            f"[{entry['status']}] {entry['path']} {suite['suite']}:{entry['line']} "
                            f"{entry['reason'].splitlines()[0]}",
                            flush=True,
                        )
                if i % 25 == 0 or i == len(pending):
                    print(f"[WAT] {i}/{len(pending)} suites", flush=True)
    counts = {path: Counter() for path in (*STAGES, "source")}
    runtime = {path: Counter() for path in ("A", "B")}
    for suite in out:
        for entry in suite["entries"]:
            counts[entry["path"]][entry["status"]] += 1
        for path, stats in suite["runtime"].items():
            runtime[path].update(stats)
    git = result(["git", "-C", str(spec), "rev-parse", "--show-toplevel"])
    snapshot = spec.name
    if git[0] == 0 and Path(git[1]).resolve() == spec:
        snapshot = result(["git", "-C", str(spec), "rev-parse", "HEAD"])[1]
    report = {
        "spec": snapshot, "wasm_tools": run([tool, "--version"]).stdout.strip(),
        "totals": counts, "runtime": runtime, "suites": out,
    }
    prefix = "wat-spec-selected" if args.suite or args.path else "wat-spec"
    (OUT / f"{prefix}-results.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    summary = "\n".join([
        "## Official WebAssembly WAT oracle", "",
        f"- Spec snapshot: {snapshot}",
        f"- Oracle: {report['wasm_tools']}",
        f"- Suites: {len(out)}",
        f"- Custom annotation assertion directives outside the core WAT gate: "
        f"{sum(len(suite['excluded_directives']) for suite in out)}",
        *(f"- {path}: {dict(counts[path])}" for path in (*STAGES, "source")),
        *(f"- {path} V8: {dict(stats)}" for path, stats in runtime.items()),
        f"- Per-case report: {prefix}-results.json", "",
    ])
    (OUT / f"{prefix}-summary.md").write_text(summary, encoding="utf-8")
    print(summary)
    return int(any(counter["failure"] for counter in counts.values()))


if __name__ == "__main__":
    raise SystemExit(main())
