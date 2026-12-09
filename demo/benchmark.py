"""Reproduce the fixture size, defined-function count, and CLI wall timings."""

import argparse
import json
import platform
import shutil
import statistics
import tempfile
import time
from pathlib import Path

from verify_oracle import FIXTURES, OUT, ROOT, binaryen_feature_flags, run, v8_validate


def measure(cmd, output, repeat):
    timings = []
    for i in range(repeat + 1):
        output.unlink(missing_ok=True)
        start = time.perf_counter()
        run(cmd)
        elapsed = (time.perf_counter() - start) * 1000
        if i > 0:
            timings.append(elapsed)
    return timings


def inspect(cli, wasm):
    return json.loads(run([cli, "inspect", str(wasm), "--format", "json"]).stdout)


def markdown(rows):
    lines = [
        "| Fixture | Optimizer | Size (B) | Saved | Defined functions | Median (ms) |",
        "|---|---|---:|---:|---:|---:|",
    ]
    for row in rows:
        lines.append(
            f"| `{row['fixture']}` | {row['optimizer']} {row['preset']} | "
            f"{row['before_bytes']:,} -> {row['after_bytes']:,} | {row['saved_pct']:.2f}% | "
            f"{row['before_funcs']:,} -> {row['after_funcs']:,} | {row['median_ms']:.1f} |"
        )
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeat", type=int, default=5, help="Measured runs per entry, after one warm-up")
    parser.add_argument("--out", type=Path, default=OUT / "benchmark.json", help="Raw measurements in JSON")
    args = parser.parse_args()
    if args.repeat < 1:
        parser.error("--repeat must be positive")
    release = ROOT / "_build" / "native" / "release" / "build" / "cmd" / "main"
    cli = next((str(release / n) for n in ("main.exe", "main") if (release / n).is_file()), None)
    if cli is None:
        parser.error("build the native release CLI first: moon build --target native --release --deny-warn cmd/main")
    binaryen = shutil.which("wasm-opt")
    binaryen_flags = binaryen_feature_flags(binaryen) if binaryen else []
    wasm_tools = shutil.which("wasm-tools")
    fixtures = sorted(FIXTURES.glob("moonbit-*.wasm"))
    if not fixtures:
        parser.error(f"no MoonBit fixtures found in {FIXTURES}")

    metadata = {
        "platform": platform.platform(),
        "python": platform.python_version(),
        "moon": run(["moon", "version"]).stdout.strip(),
        "binaryen": run([binaryen, "--version"]).stdout.strip() if binaryen else None,
        "binaryen_flags": binaryen_flags,
        "wasm_tools": run([wasm_tools, "--version"]).stdout.strip() if wasm_tools else None,
        "node": run(["node", "--version"]).stdout.strip(),
        "repeat": args.repeat,
        "warmups": 1,
        "timing": "CLI wall time (startup, reading, optimization, and writing)",
    }
    if not binaryen:
        print("Binaryen comparison skipped (wasm-opt missing from PATH).")
    rows = []
    with tempfile.TemporaryDirectory(prefix="moon-wasm-opt-benchmark-") as tmp:
        output = Path(tmp) / "optimized.wasm"
        for fixture in fixtures:
            source = str(fixture)
            before = inspect(cli, fixture)
            for preset in ("-O1", "-O2", "-Oz"):
                commands = [
                    ("MoonBit", [cli, "opt", source, "--out", str(output), preset]),
                ]
                if binaryen:
                    commands.append(("Binaryen", [binaryen, preset, *binaryen_flags, source, "-o", str(output)]))
                for optimizer, cmd in commands:
                    try:
                        timings = measure(cmd, output, args.repeat)
                        v8_validate(output)
                        run([cli, "validate", str(output)])
                        if wasm_tools:
                            run([wasm_tools, "validate", str(output)])
                    except RuntimeError as err:
                        raise RuntimeError(f"{fixture.name}, {optimizer} {preset}: {err}") from err
                    after = inspect(cli, output)
                    before_bytes = before["total_bytes"]
                    after_bytes = after["total_bytes"]
                    rows.append({
                        "fixture": fixture.name,
                        "optimizer": optimizer,
                        "preset": preset,
                        "before_bytes": before_bytes,
                        "after_bytes": after_bytes,
                        "saved_pct": (before_bytes - after_bytes) * 100 / before_bytes,
                        "before_funcs": before["defined_func_count"],
                        "after_funcs": after["defined_func_count"],
                        "median_ms": statistics.median(timings),
                        "times_ms": timings,
                    })

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps({"environment": metadata, "results": rows}, indent=2) + "\n", encoding="utf-8")
    print(markdown(rows))
    print(f"Raw timings: {args.out}")


if __name__ == "__main__":
    main()
