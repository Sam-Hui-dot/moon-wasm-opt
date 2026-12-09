"""Attribute the -Oz corpus gap with section sizes and Binaryen v133 ablations."""

import argparse
import json
import shutil
import tempfile
from pathlib import Path

from benchmark import inspect
from verify_oracle import FIXTURES, OUT, binaryen_feature_flags, find_cli_cmd, run


GROUPS = {
    "inlining": ("inlining-optimizing",),
    "signature": ("dae-optimizing", "signature-pruning", "signature-refining"),
    "gc-fields": ("gsi", "directize", "heap2local", "heap-store-optimization", "global-refining"),
    "subtyping": ("local-subtyping", "optimize-casts"),
    "cfg-stack": ("merge-blocks", "remove-unused-brs", "optimize-instructions", "code-pushing", "vacuum"),
    "similar-icf-outline": ("merge-similar-functions", "duplicate-function-elimination", "outlining", "code-folding"),
    "data-type-layout": ("memory-packing", "reorder-types"),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-cli", required=True, type=Path)
    parser.add_argument("--out", default=OUT / "w4-profile.json", type=Path)
    args = parser.parse_args()
    baseline = args.baseline_cli.resolve()
    binaryen = shutil.which("wasm-opt")
    cli = find_cli_cmd()
    if not baseline.is_file() or not binaryen or len(cli) != 1:
        parser.error("the W4 and baseline native release CLIs and Binaryen v133 on PATH are required")
    version = run([binaryen, "--version"]).stdout.strip()
    if "version 133" not in version.split(" (")[0]:
        parser.error(f"expected Binaryen v133, found {version}")
    flags = binaryen_feature_flags(binaryen)
    fixtures = sorted(FIXTURES.glob("moonbit-*.wasm"))
    corpus = sorted((OUT / "corpus").glob("moon-*.wasm"))
    if len(fixtures) != 4 or len(corpus) != 6:
        parser.error("expected four core fixtures and six binaries from verify_corpus.py --build-only")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    results = {}
    with tempfile.TemporaryDirectory(prefix="w4-profile-") as tmp:
        destination = Path(tmp) / "result.wasm"
        report_path = Path(tmp) / "report.json"
        for source in [*fixtures, *corpus]:
            rows = {"input": inspect(cli[0], source)}
            for name, executable in (("baseline", baseline), ("w4", cli[0])):
                run([str(executable), "opt", str(source), "-Oz", "--out", str(destination),
                     "--report-format", "json", "--report-out", str(report_path)])
                report = json.loads(report_path.read_text(encoding="utf-8"))
                rows[name] = inspect(cli[0], destination) | {"passes": report["passes"]}
            for name, passes in (("binaryen", ()), *GROUPS.items()):
                run([binaryen, "-Oz", *flags, *(f"--skip-pass={p}" for p in passes),
                     str(source), "-o", str(destination)])
                rows[name] = inspect(cli[0], destination)
            results[source.name] = rows
            print(source.name, *(f"{name}={rows[name]['total_bytes']:,} B "
                                 f"/ {rows[name]['defined_func_count']} funcs"
                                 for name in ("baseline", "w4", "binaryen")), sep=" | ")
    args.out.write_text(
        json.dumps({"binaryen": version, "ablation_groups": GROUPS, "fixtures": results}, indent=2)
        + "\n",
        encoding="utf-8",
    )
    print(f"Section sizes, pass ledgers, and non-additive ablations: {args.out}")


if __name__ == "__main__":
    main()
