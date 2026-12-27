"""Offline negative controls. No tool installation or cached reports required."""

import unittest

import generate_verification_receipt as r


class ReceiptTests(unittest.TestCase):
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
