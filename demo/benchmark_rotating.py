"""Time three native CLIs sequentially on the pinned W10 corpus after verification."""

import argparse
import platform
import shutil
import statistics
import tempfile
import time
from pathlib import Path

from verify_corpus import CORPUS, PROBES, checked_inputs, optimizer_command, sha256
from corpus_utils import check_report, require_v133, write_report
from verify_external import breakdown
from verify_oracle import binaryen_feature_flags, run


def rotations(names, repeat):
    for i in range(repeat):
        start = i % len(names)
        yield names[start:] + names[:start]


def measure_rotating(commands, output, orders, *, inspector=None):
    details = {}
    samples = {name: [] for name in commands}
    sizes = {}
    hashes = {}
    for index, order in enumerate([list(commands), *orders]):
        for name in order:
            output.unlink(missing_ok=True)
            start = time.perf_counter()
            run(commands[name])
            elapsed = (time.perf_counter() - start) * 1000
            size = output.stat().st_size
            if not size or sizes.setdefault(name, size) != size:
                raise ValueError(f"{name}: empty or inconsistent output size")
            digest = sha256(output)
            if hashes.setdefault(name, digest) != digest:
                raise ValueError(f"{name}: inconsistent output SHA-256")
            if index:
                samples[name].append(elapsed)
            elif inspector is not None:
                # Inspect only warmups, outside timing. The digest above binds
                # these section counts to every measured output.
                details[name] = breakdown(inspector, output)
    return {
        name: {**details.get(name, {}), "bytes": sizes[name], "sha256": hashes[name], "samples": {"wall_ms": values},
               "medians": {"wall_ms": statistics.median(values)}}
        for name, values in samples.items()
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-cli", type=Path, required=True)
    parser.add_argument("--current-cli", type=Path, required=True)
    parser.add_argument("--corpus-dir", type=Path, default=CORPUS)
    parser.add_argument("--preset", choices=("O1", "O2", "Oz"), default="Oz")
    parser.add_argument("--repeat", type=int, default=5)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    check_report(parser, args.out)
    if args.repeat < 1:
        parser.error("repeat must be positive")
    try:
        inputs, hashes, provenance = checked_inputs(args.corpus_dir.resolve(), PROBES, historical=True)
    except (ValueError, OSError) as error:
        parser.error(str(error))
    binaryen = shutil.which("wasm-opt")
    if not binaryen or not args.baseline_cli.is_file() or not args.current_cli.is_file():
        parser.error("two native release CLIs and wasm-opt v133 are required")
    if sha256(args.baseline_cli) == sha256(args.current_cli):
        parser.error("baseline and current CLI must be distinct binaries")
    version = run([binaryen, "--version"]).stdout.strip()
    require_v133(parser, version)
    flags = binaryen_feature_flags(binaryen)
    tools = {"baseline": args.baseline_cli.resolve(), "current": args.current_cli.resolve(),
             "v133": Path(binaryen)}
    orders = list(rotations(list(tools), args.repeat))
    preset = "-" + args.preset
    results = {}
    report = {
        "input_mode": "w10-reuse", "inputs": hashes, "projects": provenance,
        "environment": {"platform": platform.platform(), "binaryen": version, "binaryen_flags": flags,
                        "tools": {k: {"path": str(v), "sha256": sha256(v)} for k, v in tools.items()}},
        "preset": preset, "warmup_order": list(tools), "measured_orders": orders, "results": results,
    }
    with tempfile.TemporaryDirectory() as tmp:
        output = Path(tmp) / "optimized.wasm"
        for path, _ in inputs:
            commands = {
                key: optimizer_command(exe, path, preset, output,
                                       binaryen_flags=flags if key == "v133" else None)
                for key, exe in tools.items()
            }
            results[path.name] = measure_rotating(commands, output, orders, inspector=tools["current"])
            print(f"[TIMED] {path.name}")
    report["sum_medians_ms"] = {
        name: sum(row[name]["medians"]["wall_ms"] for row in results.values()) for name in tools
    }
    write_report(args.out, report)
    print(report["sum_medians_ms"])


if __name__ == "__main__":
    main()
