"""Offline negative controls. No tool installation or cached reports required."""

from contextlib import redirect_stdout
from functools import partial
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import generate_verification_receipt as r


class ReceiptTests(unittest.TestCase):
    def test_check_on_another_branch_and_detached_head(self):
        # Real Git ancestry and worktree checks with a minimal stand-in for the local measurements.
        with tempfile.TemporaryDirectory() as tmp:
            run = partial(r.run, cwd=tmp)
            run(["git", "init", "-q", "-b", "development"])
            source = Path(tmp, "source.mbt")
            source.write_text("original", encoding="utf-8")
            receipt = Path(tmp, "docs/verification-receipt.json")
            receipt.parent.mkdir()

            def commit(message):
                run(["git", "add", "."])
                run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                     "commit", "--no-gpg-sign", "-qm", message])

            commit("source")
            with patch.object(r, "run", run), patch.object(r, "RECEIPT", receipt), \
                    patch.object(r, "generate", lambda sha: {"source_commit": sha}), \
                    patch("sys.argv", ["receipt"]) as argv, redirect_stdout(io.StringIO()):
                r.main()
                commit("receipt")
                argv.append("--check")
                run(["git", "switch", "-qc", "integration"])
                r.main()
                run(["git", "switch", "-q", "--detach"])
                r.main()
                source.write_text("changed", encoding="utf-8")
                with self.assertRaisesRegex(ValueError, "commit source"):
                    r.main()
                commit("drift")
                with self.assertRaisesRegex(ValueError, "local evidence"):
                    r.main()

    def test_wasmtime_receipt_is_complete(self):
        w = r.wasi
        report = {"wasmtime": "wasmtime " + w.VERSION, "adapter_sha256": w.ADAPTER, "upstream": w.SOURCE, "results": {}}
        for name in [*w.CASES, w.LEGACY]:
            values = ({"trap": "unreachable", "exit_code": w.TRAP_EXIT} if name == w.LEGACY else
                      {c.name: w.expected(name, c) for c in w.CASES[name]})
            report["results"][name] = {
                mode: {"bytes": 100, "sha256": "a" * 64, "observed": values,
                       "validated": ["component validate", "validate", "wasm-tools", "V8"]}
                for mode in w.VARIANTS}
        r.wasmtime_matrix(report)
        for key, bad in (("bytes", 101), ("sha256", "bad"), ("observed", {}),
                         ("validated", ["wasm-tools"])):
            row = report["results"][w.COMMAND]["moon-Oz"]
            with self.subTest(key=key), patch.dict(row, {key: bad}), self.assertRaises(ValueError):
                r.wasmtime_matrix(report)
        with patch.dict(report, upstream={}), self.assertRaisesRegex(ValueError, "revision"):
            r.wasmtime_matrix(report)
        report["platform"] = "Windows"
        linux = {"platform": "Linux", "wasmtime": report["wasmtime"], "results": {
            n: {k: {"sha256": row["sha256"], "observed": row["observed"] if n != w.LEGACY else
                    {"trap": "unreachable", "exit_code": 134}} for k, row in group.items()}
            for n, group in report["results"].items()}}
        r.check_linux(report, linux)
        linux["results"]["wazero-cat"]["split-O2"]["sha256"] = "b" * 64
        with self.assertRaisesRegex(ValueError, "Linux replay"):
            r.check_linux(report, linux)
        del report["results"][w.LEGACY]["split-O1"]
        with self.assertRaises(ValueError):
            r.wasmtime_matrix(report)

    def test_recursive_wire_accounting(self):
        h = b"\0asm\x0d\0\x01\0"
        core = b"\0asm\1\0\0\0" + b"\0\x78\0" + bytes(119)
        report = r.profile(h + b"\x01\x82\x01" + core)
        self.assertEqual(report["sections"]["root/core[0]/custom:[0]"], 122)
        self.assertEqual(report["without_custom"], 18)
        with self.assertRaises(ValueError):
            r.profile(h + b"\x01\x82\x01" + core[:-1])

    def test_moon_versions_exclude_paths(self):
        moon = "moon 0.1.20261218 (6ec65ea 2026-12-18)"
        moonc = "moonc v1.0.0-rc3+59b6157b9 (2026-12-22)"
        for path in ("", " /opt/moon/bin", " /Users/name (work)/bin", r" C:\Program Files\moon", " ~/bin"):
            self.assertEqual(r.moon_versions([moon + path, moonc + path, "moonrun x (date)"]),
                             {"moon": moon, "moonc": moonc})
        with self.assertRaises(ValueError):
            r.moon_versions([moon, "moonc invalid /opt/bin"])

    def test_cli_drift_is_fatal(self):
        for bad in ({}, {"cli_sha256": "b" * 64}):
            with self.assertRaisesRegex(ValueError, "hot: CLI hash mismatch"):
                r.single_cli("a" * 64, {"first": {"cli_sha256": "a" * 64}, "hot": bad})

    def test_regression_provenance(self):
        cli, wt, spec, node = "a" * 64, "wasm-tools 1.227.1", "wasm-tools 1.264.0 (rev)", "v24"
        fields = dict(cli_sha256=cli, wasm_tools=spec, spec_rev=r.PIN, node=node)
        reports = {name: fields.copy() for name in ("validate-spec", "wat-spec", "interp", "spec-summary")}
        del reports["validate-spec"]["node"]
        reports["property"] = dict(cli_sha256=cli, wasm_tools=wt, node=node)

        def check():
            summary = "\n".join(f"- {k}: {v}" for k, v in reports["spec-summary"].items())
            r.check_regression_tools(reports, summary, cli, wt, spec, node)

        check()
        for name, report in reports.items():
            for key in list(report):
                with self.subTest(report=name, field=key):
                    value = report.pop(key)
                    with self.assertRaisesRegex(ValueError, name):
                        check()
                    report[key] = "b" * 64
                    with self.assertRaisesRegex(ValueError, name):
                        check()
                    report[key] = value

    def test_canonical_json(self):
        data = {"é": "月", "a": [1, 2]}
        self.assertEqual(r.canonical(data), '{"a":[1,2],"é":"月"}'.encode())
        r.check({"payload": data, "payload_sha256": r.checksum(data)}, data)

    def test_corrupt_digest(self):
        with self.assertRaisesRegex(ValueError, "digest"):
            r.check({"payload": {}, "payload_sha256": "0" * 64}, {})

    def test_rehashed_but_inconsistent_with_evidence(self):
        changed = {"wins": 8}
        with self.assertRaisesRegex(ValueError, "local evidence"):
            r.check({"payload": changed, "payload_sha256": r.checksum(changed)}, {"wins": 7})

    def test_missing_field(self):
        with self.assertRaises(ValueError):
            r.check({"payload": {}}, {})

    def test_duplicate_key(self):
        with self.assertRaises(ValueError):
            r.unique([("fixture", 1), ("fixture", 2)])

    def test_wrong_preset_or_duplicate_sample(self):
        for keys in (["-O1", "-Os", "-Oz"], ["-O1", "-O2", "-O2"], ["-O1", "-O2"]):
            with self.assertRaises(ValueError):
                r.dimensions(keys, r.PRESETS)

    def test_invalid_measurements(self):
        for value in (-1, 0, float("nan"), float("inf"), True, "5"):
            with self.assertRaises(ValueError):
                r.positive(value)
        with self.assertRaises(ValueError):
            r.size(3.5)

    def test_median_mismatch(self):
        self.assertEqual(r.median([9, 2, 5], 5), 5)
        for samples, expected in (([9, 2, 5], 9), ([1, 2], 1.5), ([0, 2, 5], 2)):
            with self.assertRaises(ValueError):
                r.median(samples, expected)

    def test_extra_field_is_not_ignored(self):
        with self.assertRaises(ValueError):
            r.check({"payload": {}, "payload_sha256": r.checksum({}), "wins": 8}, {})

    def test_hot_batch_shape(self):
        row = {"name": "MoonJLS", "file": "moonjls.wasm", "sha256": r.COMMUNITY["moonjls.wasm"],
               "variants": {tool: {"bytes": 42, "sha256": "a" * 64, "samples": [[1] * 71] * 6}
                            for tool in r.TOOLS}}
        hot = {"preset": "-O2", "results": [row] + [{"name": name} for name in
               ("moon-cel-gc", "moonflac", "cutoff", "kernel-wasmgc", "self-lib-wasmgc")],
               "warmups": {"processes": 6, "hot": 72, "timed": 72, "balanced": True}}
        pins = {(row["file"], tool): (42, "a" * 64) for tool in r.TOOLS}
        with self.assertRaisesRegex(ValueError, "hot batch count"):
            r.hot_summary(hot, pins)
        row["variants"]["baseline"]["sha256"] = "b" * 64
        with self.assertRaisesRegex(ValueError, "hot output differs"):
            r.hot_summary(hot, pins)

    def test_truncated_hot_matrix(self):
        with self.assertRaises(ValueError):
            r.hot_summary({"results": []}, {})

    def test_missing_negative_controls(self):
        with self.assertRaises(ValueError):
            r.components({"runtime": dict.fromkeys(r.PROBES | {"linear", "self-gc", "wasi-cli"}
                                                   | r.PINS.keys()), "rejected": []},
                         {"runtime": dict.fromkeys(r.SIX | r.PINS.keys())})

    def test_wrong_destructor_count(self):
        output = {"result": {"values": [10, 7, 10, 21, 5, 6, 11], "drops": [1, 1, 2, 3]}, "log": []}
        with self.assertRaises(ValueError):
            r.observations({"resources": {"output": output}})

    def test_wrong_callback_order(self):
        log = [["adjust", [x], x + 3] for x in (8, -7, 12, 0)]
        result = {"ok": {"x": -4, "y": 11}, "err": 15, "post": 2, "trap": "unreachable"}
        with self.assertRaises(ValueError):
            r.observations({"abi": {"output": {"result": result, "log": log}}})

    def test_missing_trap(self):
        with self.assertRaises(ValueError):
            r.observations({"wasi-cli": {"output": {"result": None, "log": []}}})

    def test_no_success_from_empty_log(self):
        with self.assertRaises(ValueError):
            r.gates("")

    def test_pooled_timing_preserves_samples(self):
        def report(group):
            tools = {k: {"samples_ms": group} for k in ("moon", "split")}
            return {"results": {n: dict.fromkeys(r.PRESETS, tools) for n in r.SIX}}

        a, b, c = report([1, 2, 3]), report([4, 5, 6, 7, 8, 9]), report([10, 11, 12])
        self.assertEqual(r.pooled_six(a, b, c)["-O1"]["moon"]["sum_ms"], 39)
        with self.assertRaises(ValueError):
            r.pooled_six(a, c, b)

    def test_strict_wins(self):
        totals = r.core_totals([{"moon": (100, 2), "v133": (100, 3)},
                                {"moon": (90, 4), "v133": (100, 3)}])
        self.assertEqual(totals["wins"], 1)
        self.assertEqual(totals["moon"], {"bytes": 190, "ms": 6})


if __name__ == "__main__":
    unittest.main()
