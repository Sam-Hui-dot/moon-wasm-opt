"""Same-input byte counts and independent runtime probes. No timing or ranking by failed cells."""

import argparse
import copy
import json
import os
import re
from pathlib import Path
import subprocess
import tempfile

import benchmark_component
import component_runtime as jco
from component_fixtures import tools
import verify_component
import verify_corpus as fixed
import verify_external as external
from verify_oracle import OUT, ROOT, run
import verify_wasi_wasmtime as wasi

REV = "558b6c5b3f3dbd4e6500b758d0c04566f8ac6353"
MODES = ("moon-O2", "moon-Oz", "wite-O2", "wite-Oz", "wite-Oz-converge")
BINARYEN = ("binaryen-O2", "binaryen-Oz")
REPORT = OUT / "wite-results.json"


def build_wite(directory):
    if directory.is_relative_to(ROOT):
        raise ValueError("build wite outside this repository")
    if not directory.exists():
        run(["git", "init", directory])
        run(["git", "fetch", "--depth=1", "https://github.com/mizchi/wite.git", REV], cwd=directory)
        run(["git", "checkout", "--detach", REV], cwd=directory)
    if (run(["git", "rev-parse", "HEAD"], cwd=directory).stdout.strip() != REV or
            run(["git", "status", "--porcelain"], cwd=directory).stdout):
        raise ValueError(f"expected clean external wite checkout at {REV}")
    run(["moon", "build", "--target", "js", "--release", "src/cmd/wite"], cwd=directory)
    return directory / "_build/js/release/build/cmd/wite/wite.js"


def command(mode, src, dest, component, cli, wite, flags):
    tool, preset, *extra = mode.split("-", 2)
    if tool == "wite":
        return ["node", wite, "build", src, "-" + preset, *("--" + x for x in extra), "--out", dest]
    if tool == "binaryen":
        return ["wasm-opt", "-" + preset, *flags, src, "-o", dest]
    return [cli, "opt-component" if component else "opt", src, "-" + preset,
            *("--" + x for x in extra), "--out", dest]


def summary(text, work):
    text = text.replace(str(work), "<work>").replace(str(ROOT), "<repo>")
    if "Caused by:" in text and "Command failed" in text:
        text = text[text.index("Caused by:"):]
    elif "Command failed" in text:
        text = text.split("\n", 1)[-1]
    return " ".join(text.split())[:400]


def invoke(cmd, work):
    try:
        result = subprocess.run(cmd, cwd=work, capture_output=True, timeout=180,
                                encoding="utf-8", errors="replace")
    except subprocess.TimeoutExpired:
        return {"exit": None, "error": "timeout after 180s"}
    record = {"exit": result.returncode}
    if result.returncode:
        record["error"] = summary(result.stderr or result.stdout, work)
    return record


def probe(group, name, src, path, work, project, fixtures):
    if group == "command":
        return wasi.execute(name, path)
    if group in ("historical", "upstream", "control"):
        data = jco.execute(work, {name: {"original": path}}, capture_errors=True)
        return data[name]["output"]
    if group == "external":
        output = external.run("node", "-e", external.probe_for(src), "--", path, "--report-notice")
        return json.loads(output)
    return fixed.verify_runtime(src, path, project, fixtures, require_identity=False)


def evaluate(row, group, name, src, path, work, project, fixtures, baseline):
    # Attempt execution even on a validation error. Do not short-circuit on
    # another tool's result or silently drop a process that emitted bad bytes.
    try:
        value = probe(group, name, src, path, work, project, fixtures)
        if group == "command":
            row["cases"] = wasi.check_cases(name, value, baseline)
        elif group == "external":
            expected = copy.deepcopy(baseline)
            if isinstance(expected["result"], dict) and "license" in expected["result"]:
                row["notice_preserved"] = value["result"].pop("license") == expected["result"].pop("license")
            if value != expected:
                raise ValueError("V8 export list or probe result changed")
        elif value != baseline:
            raise ValueError(f"runtime mismatch: {str(value)[:180]} vs {str(baseline)[:180]}")
        row["runtime"] = True
    except (RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        row["runtime"] = False
        if isinstance(exc, subprocess.CalledProcessError):
            row["probe_exit"] = exc.returncode
            error = exc.stderr or str(exc)
        else:
            error = str(exc)
        row["runtime_error"] = summary(error, work) or type(exc).__name__


def passed(row):
    return (row["build"]["exit"] == 0 and row.get("validation", {}).get("exit") == 0
            and row.get("runtime") is True)


def compare(group, name, src, work, cli, tool, wite, flags, project=None, fixtures=None):
    component = group not in ("fixed", "external")
    original = jco.digest(src)
    run([tool, "validate", "--features", "all", src])
    baseline = probe(group, name, src, src, work, project, fixtures)
    if group == "command":
        wasi.check_cases(name, baseline, baseline)
    rows = {}
    modes = MODES if component else MODES + BINARYEN
    # Replay W24's preservation policy separately from the plain presets.
    if group == "external" and isinstance(baseline["result"], dict) and baseline["result"].get("license"):
        modes += ("moon-O2-keep-custom", "moon-Oz-keep-custom")
    for mode in modes:
        dest = work / f"{name}-{mode}.wasm"
        dest.unlink(missing_ok=True)
        cmd = command(mode, src, dest, component, cli, wite, flags)
        rows[mode] = row = {"build": invoke(cmd, work)}
        if jco.digest(src) != original:
            raise RuntimeError(f"{mode} modified input {name}")
        if dest.is_file():
            row.update(bytes=dest.stat().st_size, sha256=jco.digest(dest),
                       validation=invoke([tool, "validate", "--features", "all", dest], work))
            evaluate(row, group, name, src, dest, work, project, fixtures, baseline)
        elif not row["build"]["exit"]:
            row["build"].setdefault("error", "no output file")
        print(group, name, mode, row.get("bytes", "-"), "OK" if passed(row) else row, flush=True)
    return {"group": group, "bytes": src.stat().st_size, "sha256": original, "outputs": rows}


def redact_paths(message):
    # Include paths with spaces, stopping at quotes or a diagnostic separator.
    return re.sub(r"""(?:file://(?:/?[A-Za-z]:)?|[A-Za-z]:[\\/]|~[\\/]|\\\\|(?<!\w)/|\.\.[\\/])[^"'<>|\x60:\r\n]*""",
                  "<file>", message)


def public_report(measurement):
    """Keep diagnostics and exit statuses without local paths or JS stacks."""
    result = copy.deepcopy(measurement)
    tools = result.get("tools", {})
    if "moon" in tools:
        tools["moon"] = [redact_paths(line) for line in tools["moon"]]
    for item in result["inputs"].values():
        for row in item["outputs"].values():
            for stage in ("build", "validation"):
                if "error" in row.get(stage, {}):
                    row[stage]["error"] = redact_paths(row[stage]["error"])
            if "runtime_error" not in row:
                continue
            message = row["runtime_error"]
            for marker in ("ComponentError:", "RuntimeError:", "CompileError:"):
                if marker in message:
                    message = message[message.index(marker):]
                    break
            prefix, failed, _ = message.partition(", stderr b'Error: failed to run main module")
            if failed:
                message = prefix + ", failed to run main module"
            message = message.split(" at ")[0]
            row["runtime_error"] = redact_paths(message)
    return result


def markdown(inputs):
    lines = []
    for kind, modes in (("Core", MODES + BINARYEN), ("Component", MODES)):
        lines += [f"## {kind}", "", "| 输入 | 原件（字节） | " + " | ".join(modes) + " |",
                  "|---|---:|" + "---:|" * len(modes)]
        for name, item in inputs.items():
            if ("binaryen-O2" in item["outputs"]) != (kind == "Core"):
                continue
            values = []
            for mode in modes:
                row = item["outputs"][mode]
                value = str(row.get("bytes", "—"))
                if row["build"]["exit"] != 0 or "bytes" not in row:
                    value += " B"
                elif row["validation"]["exit"] != 0:
                    value += " V"
                elif not row["runtime"]:
                    value += " R"
                if row.get("notice_preserved") is False:
                    value += " †"
                values.append(value)
            lines.append(f"| {name} | {item['bytes']} | " + " | ".join(values) + " |")
        lines.append("")
    lines.append("B 构建失败 · V 静态校验失败 · R 运行不符 · † 许可段变化或缺失")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wite-dir", type=Path, help="reuse a clean pinned checkout outside this repo")
    parser.add_argument("--projects-dir", type=Path, default=ROOT.parent)
    parser.add_argument("--corpus-dir", type=Path, default=fixed.CORPUS)
    parser.add_argument("--external-dir", type=Path, default=OUT / "w17/inputs")
    args = parser.parse_args()
    os.environ["MOON_WORK"] = "off"
    cli, tool = tools(parser)
    projects = {k: args.projects_dir.resolve() / k for k in fixed.PROBES}
    fixtures = fixed.read_cli_fixtures(projects)
    corpus = args.corpus_dir.resolve()
    sources, _, _ = fixed.checked_inputs(corpus, projects, historical=True)
    apps = external.fetch_inputs(args.external_dir.resolve(), False, community=True)
    info = wasi.versions(parser, tool)
    info.update(jco.install())
    with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory(dir=OUT) as artifacts:
        wite = build_wite(args.wite_dir.resolve() if args.wite_dir else Path(tmp).resolve() / "wite")
        work = Path(artifacts)
        info.update(wite_commit=REV, wite_js_sha256=jco.digest(wite), cli_sha256=jco.digest(Path(cli)),
                    moon=run(["moon", "version", "--all"]).stdout.splitlines()[:2])
        historical, _ = benchmark_component.corpus(tool, work, corpus)
        inputs = {}
        groups = [("fixed", [(p, project, p.name) for p, project in sources]),
                  ("external", [(p, None, p.name) for p in apps])]
        groups += [(group, [(p, None, n) for n, p in paths.items()]) for group, paths in (
            ("historical", historical), ("upstream", jco.upstream()),
            ("command", wasi.commands(tool, work)), ("control", verify_component.controls(tool, work)))]
        for group, items in groups:
            for src, project, name in items:
                if name in inputs:
                    raise ValueError(f"duplicate fixture: {name}")
                inputs[name] = compare(group, name, src, work, cli, tool, wite, info["flags"], project, fixtures)
    REPORT.write_text(json.dumps({"tools": info, "inputs": inputs}, indent=2) + "\n", encoding="utf-8")
    REPORT.with_suffix(".md").write_text(markdown(inputs), encoding="utf-8")
    public = public_report({"tools": info, "inputs": inputs})
    (OUT / "wite-public.json").write_text(json.dumps(public, indent=2) + "\n", encoding="utf-8")
    for mode in MODES + BINARYEN:
        rows = [v["outputs"][mode] for v in inputs.values() if mode in v["outputs"]]
        print(mode, sum(map(passed, rows)), "/", len(rows))
    if any(not passed(r) for v in inputs.values() for m, r in v["outputs"].items() if m.startswith("moon-")):
        raise SystemExit("moon output did not pass all probes")


if __name__ == "__main__":
    main()
