"""Compare one-shot opt-component with a split / wasm-opt v133 / repack pipeline."""

import argparse
import json
import platform
import re
import shutil
import statistics
import tempfile
import time
from pathlib import Path

import component_runtime as runtime
from component_runtime import digest
from component_fixtures import (PRESETS, assemble, cli_shell, map_cores, real_components,
                                stripped_size, tools)
from corpus_utils import require_v133
from verify_oracle import FIXTURES, OUT, binaryen_feature_flags, run

PAIR = """(component $probes
  (core module $tla)
  (core module $zk)
  (core instance $a (instantiate $tla))
  (core instance $b (instantiate $zk))
  (func (export "tla") (param "seed" s32) (result s32)
    (canon lift (core func $a "corpus_probe")))
  (func (export "zk") (param "seed" s32) (result s32)
    (canon lift (core func $b "corpus_probe"))))
"""


def corpus(tool, work, directory):
    pins = json.loads(Path(__file__).with_name("w10-inputs.json").read_text(encoding="utf-8"))
    inputs = {}
    for name, expected in pins["inputs"].items():
        if name.startswith(("moonbit-", "moon-tla-", "moon-zk-")):
            path = (FIXTURES if name.startswith("moonbit-") else directory) / name
            inputs[name] = digest(path)
            if inputs[name] != expected:
                raise ValueError(f"{name}: expected W10 SHA-256 {expected}")
    paths = real_components(tool, work)
    gc = []
    for project in ("moon-tla", "moon-zk"):
        cli = directory / f"{project}-wasm.wasm"
        paths[project] = assemble(tool, work, project, cli_shell(tool, cli), [None, cli])
        gc.append(directory / f"{project}-wasm-gc.wasm")
    paths["pair-gc"] = assemble(tool, work, "pair-gc", PAIR, gc)
    return paths, inputs


def module_ranges(tool, source):
    dump = run([tool, "objdump", source]).stdout
    return [(int(a, 16), int(b, 16)) for a, b in
            re.findall(r"^\s+module\s+\|\s+(0x[\da-f]+)\s+-\s+(0x[\da-f]+)", dump, re.M)]


def split_optimize(binaryen, flags, source, preset, dest, work, tool):
    original = work / "core.wasm"
    output = work / "optimized-core.wasm"

    data = source.read_bytes()
    # Keep the historical envelope-only splitter for the six W23 inputs.
    # Upstream inputs include wasm-tools discovery in the cold wall time.
    ranges = iter(module_ranges(tool, source)) if source.stem in runtime.PINS else None

    def optimize(raw):
        if ranges is not None:
            start, end = next(ranges)
            if raw != data[start:end]:
                raise ValueError("wasm-tools and envelope decoder disagree")
            raw = data[start:end]
        original.write_bytes(raw)
        output.unlink(missing_ok=True)
        run([binaryen, preset, *flags, original, "-o", output])
        return output.read_bytes()

    dest.write_bytes(map_cores(data, optimize))
    if ranges is not None and next(ranges, None) is not None:
        raise ValueError("unused wasm-tools module range")


def validate(tool, path):
    run([tool, "validate", "--features", "all", path])
    return run([tool, "component", "wit", path]).stdout


def measure(clis, tool, binaryen, flags, source, preset, work, wit, orders, batch, core_count):
    dest = work / "result.component.wasm"
    results = {}
    for i, order in enumerate(orders):
        for name in order:
            dest.unlink(missing_ok=True)
            start = time.perf_counter()
            if name in clis:
                result = run([clis[name], "opt-component", source, preset, "--out", dest, "--report-format", "json"])
            else:
                split_optimize(binaryen, flags, source, preset, dest, work, tool)
            ms = (time.perf_counter() - start) * 1000
            sha = digest(dest)
            if i == 0:
                if validate(tool, dest) != wit:
                    raise ValueError(f"{source.name} {preset} {name}: WIT changed")
                results[name] = {"bytes": dest.stat().st_size, "stripped": stripped_size(tool, dest, work),
                                 "sha256": sha, "first_ms": ms, "samples_ms": []}
                snapshot = work / f"{source.stem}-{name}{preset}.wasm"
                shutil.copyfile(dest, snapshot)
                batch[name + preset] = snapshot
                if name in clis:
                    report = results[name]["report"] = json.loads(result.stdout)
                    if (report["core_module_count"] != core_count or report["after_bytes"] != results[name]["bytes"]
                            or report["before_bytes"] != source.stat().st_size):
                        raise ValueError(f"{source.name} {preset}: inconsistent module or byte counts")
            else:
                if sha != results[name]["sha256"]:
                    raise ValueError(f"{source.name} {preset} {name}: non-deterministic output")
                results[name]["samples_ms"].append(ms)
    for row in results.values():
        row["median_ms"] = statistics.median(row["samples_ms"])
    return results


def summarize(rows, names):
    totals = {k: sum(r[k] for r in rows.values()) for k in ("bytes", "stripped")}
    for preset in PRESETS:
        totals[preset] = {}
        for name in names:
            data = {k: sum(r[preset][name][k] for r in rows.values())
                    for k in ("bytes", "stripped", "first_ms", "median_ms")}
            data["saved"] = totals["bytes"] - data["bytes"]
            data["net_saved"] = totals["stripped"] - data["stripped"]
            totals[preset][name] = data
    return totals


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus-dir", type=Path, default=OUT / "corpus")
    parser.add_argument("--baseline-cli", type=Path, help="Include a previous native release build in rotations")
    parser.add_argument("--save-linear", type=Path, help="Save the linear batch under demo/out for reference execution")
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--out", type=Path, default=OUT / "component-benchmark.json")
    args = parser.parse_args()
    cli, tool = tools(parser)
    clis = {"moon": Path(cli)}
    if args.baseline_cli:
        clis["baseline"] = args.baseline_cli.resolve()
    names = [*clis, "split"]
    binaryen = shutil.which("wasm-opt")
    if not binaryen or args.repeat < 1:
        parser.error("wasm-opt v133 and a positive repeat count are required")
    version = run([binaryen, "--version"]).stdout.strip()
    require_v133(parser, version)
    flags = binaryen_feature_flags(binaryen)
    rows = {}
    summary = {"platform": platform.platform(), "binaryen": version, "flags": flags,
               "wasm_tools": run([tool, "--version"]).stdout.strip(),
               "cli_sha256": digest(Path(cli)), "results": rows}
    if args.baseline_cli:
        summary["baseline_sha256"] = digest(clis["baseline"])
    summary["environment"] = runtime.install()
    summary["upstream"] = {}
    batches = {}
    with tempfile.TemporaryDirectory(dir=OUT, prefix="components-") as temp:
        work = Path(temp)
        paths, summary["inputs"] = corpus(tool, work, args.corpus_dir.resolve())
        paths.update(runtime.upstream())
        for n, (name, path) in enumerate(paths.items()):
            batch = batches[name] = {"original": path}
            target = summary["upstream"] if name in runtime.PINS else rows
            core_count = len(module_ranges(tool, path))
            wit = validate(tool, path)
            row = target[name] = {"sha256": digest(path), "bytes": path.stat().st_size,
                                "stripped": stripped_size(tool, path, work)}
            direct = run([binaryen, "-Oz", *flags, path, "-o", work / "direct.wasm"], check=False)
            row["direct"] = {"exit": direct.returncode, "stderr": direct.stderr.strip()}
            if direct.returncode == 0 or "wasm component" not in direct.stderr.lower():
                raise ValueError(f"unexpected direct Binaryen result: {row['direct']}")
            for j, preset in enumerate(PRESETS):
                # Rotate the first tool across samples, presets and files.
                orders = []
                for i in range(args.repeat + 1):
                    k = (i + n + j) % len(names)
                    orders.append(names[k:] + names[:k])
                pair = measure(clis, tool, binaryen, flags, path, preset, work, wit, orders, batch, core_count)
                row[preset] = {**pair, "orders": orders}
                print(name, preset, *(f"{key} {r['bytes']} B {r['median_ms']:.2f} ms"
                                       for key, r in pair.items()), flush=True)
        summary["runtime"] = runtime.execute(work, batches)
        if args.save_linear:
            if OUT not in args.save_linear.resolve().parents:
                parser.error("use a directory below demo/out")
            args.save_linear.mkdir(parents=True, exist_ok=True)
            for key, path in batches["linear"].items():
                shutil.copyfile(path, args.save_linear / f"linear-{key}.wasm")
    summary["totals"] = summarize(rows, names)
    summary["upstream_totals"] = summarize(summary["upstream"], names)
    args.out.parent.mkdir(exist_ok=True, parents=True)
    args.out.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary["totals"], indent=2))
    print(json.dumps(summary["upstream_totals"], indent=2))


if __name__ == "__main__":
    main()
