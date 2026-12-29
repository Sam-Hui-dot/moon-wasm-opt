"""Run with python -m unittest discover -s demo."""

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import compare_wite as compare
import verify_corpus as corpus
import verify_wasi_wasmtime as wasi


class CorpusTests(unittest.TestCase):
    def test_wasmtime_host_logging_isolated(self):
        with (patch.dict(wasi.os.environ, WASMTIME_LOG="debug", RUST_LOG="trace", OTHER="keep"),
              patch.object(wasi.subprocess, "run") as run):
            compare.probe("command", "wasi-context", None, "app.wasm", None, None, None)
            self.assertIn("MODE=alpha", run.call_args_list[0].args[0])
            run.return_value.returncode = wasi.TRAP_EXIT
            run.return_value.stdout = b""
            run.return_value.stderr = b"wasm trap: wasm \x60unreachable\x60 instruction executed"
            wasi.trap("shim.wasm")
            for call in run.call_args_list:
                env = call.kwargs["env"]
                self.assertNotIn("WASMTIME_LOG", env)
                self.assertNotIn("RUST_LOG", env)
                self.assertEqual(env["OTHER"], "keep")
            self.assertEqual(wasi.os.environ["WASMTIME_LOG"], "debug")

    def test_wasi_byte_exact_and_expected(self):
        for name, cases in wasi.CASES.items():
            self.assertEqual({c.code for c in cases}, {0, 1})
        name = "wasi-filter"
        baseline = {c.name: (c.code, c.stdout, c.stderr) for c in wasi.CASES[name]}
        wasi.check_cases(name, baseline, baseline)
        for case, changed in (("text", (0, b"AZ\r\n", b"")), ("eof", (0, b"", b"empty input\n")),
                              ("eof", (1, b"", b"")), ("binary", (0, b"A", b""))):
            with self.subTest(case=case):
                damaged = {**baseline, case: changed}
                for reference in (baseline, damaged):
                    with self.assertRaises(ValueError):
                        wasi.check_cases(name, damaged, reference)

    def test_wite_commands_and_output_gates(self):
        for mode, flag in (("moon-O2-keep-custom", "--keep-custom"),
                           ("wite-Oz-converge", "--converge")):
            cmd = compare.command(mode, "a", "b", True, "cli", "wite", [])
            self.assertIn(flag, cmd)
            self.assertIn("a", cmd)
            self.assertEqual(cmd[-2:], ["--out", "b"])
        self.assertFalse(compare.passed({"build": {"exit": 1}}))
        for field in ("build", "validation", "runtime"):
            good = {"build": {"exit": 0}, "validation": {"exit": 0}, "runtime": True}
            self.assertTrue(compare.passed(good))
            good[field] = False if field == "runtime" else {"exit": 1}
            self.assertFalse(compare.passed(good))

    def test_comparison_diagnostics_omit_local_paths(self):
        data = {"tools": {"moon": [r"moon 1 C:\Private Folder\moon.exe", "moonc 2 ~/.Private/bin/moonc"]},
                "inputs": {"cli": {"outputs": {
            "c": {"build": {"exit": 1, "error": "failed /home/Private Folder/app.wasm: bad module i32/i64"}},
            "d": {"validation": {"exit": 1, "error": r"invalid \\server\Private\file.wasm"}},
            "e": {"runtime_error": "failed file:///C:/Private Folder/app.js"},
            "f": {"runtime_error": "failed /tmp/Private/app.js"},
            "a": {"runtime_error": "file:///D:/Private/app.js ComponentError: bad index at fn"},
            "b": {"runtime_error": r"exit 3 failed to run main module `D:\\Private\\app.wasm`"},
        }}}}
        public = json.dumps(compare.public_report(data))
        self.assertNotIn("Private", public)
        self.assertIn("bad index", public)
        self.assertIn("exit 3", public)
        self.assertIn("bad module i32/i64", public)
        self.assertIn("moonc 2", public)
        self.assertIn("Private", json.dumps(data))

    def test_guests_reject_corrupt_license_and_binaries(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(wasi, "OUT", Path(tmp)):
            cache = Path(tmp, "wazero", wasi.REV)
            cache.mkdir(parents=True)
            for relative, digest in [("LICENSE", wasi.LICENSE), *wasi.UPSTREAM.values()]:
                (cache / Path(relative).name).write_bytes(b"bad")
                with self.assertRaisesRegex(ValueError, "cached hash mismatch"):
                    wasi.fetch_guest(relative, digest)

    def test_download_retries_and_verified_cache(self):
        with (tempfile.TemporaryDirectory() as tmp, patch.object(wasi, "OUT", Path(tmp)),
              patch.object(wasi.time, "sleep"), patch.object(wasi, "urlopen") as fetch):
            fetch.side_effect = [TimeoutError(), io.BytesIO(b"ok")]
            expected = wasi.hashlib.sha256(b"ok").hexdigest()
            path = wasi.fetch_guest("LICENSE", expected)
            self.assertEqual(path.read_bytes(), b"ok")
            self.assertEqual(wasi.fetch_guest("LICENSE", expected), path)
            self.assertEqual(fetch.call_count, 2)
            fetch.reset_mock()
            fetch.side_effect = TimeoutError()
            with self.assertRaises(TimeoutError):
                wasi.adapter()
            self.assertEqual(fetch.call_count, 3)
            fetch.side_effect = [io.BytesIO(b"bad")]
            with self.assertRaisesRegex(ValueError, "download hash mismatch"):
                wasi.adapter()
            self.assertEqual(list(Path(tmp, "wasmtime", wasi.VERSION).iterdir()), [])

    def test_adapter_rejects_corrupt_cache(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(wasi, "OUT", Path(tmp)):
            cache = Path(tmp, "wasmtime", wasi.VERSION)
            cache.mkdir(parents=True)
            (cache / "wasi_snapshot_preview1.command.wasm").write_bytes(b"bad")
            with self.assertRaisesRegex(ValueError, "cached hash mismatch"):
                wasi.adapter()

    def test_reuse_rejects_incomplete_or_substituted_inputs_before_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for project in corpus.PROBES:
                for target in ("wasm", "wasm-gc"):
                    (root / f"{project}-{target}.wasm").touch()
            (root / "inputs.json").write_text("{}", encoding="utf-8")
            fixtures = sorted(corpus.FIXTURES.glob("moonbit-*.wasm"))
            own = root / "fixtures"
            own.mkdir()
            for path in fixtures[:2]:
                (own / path.name).touch()
            with (
                patch.object(corpus, "CORPUS", root),
                patch.object(corpus, "FIXTURES", own),
                patch.object(sys, "argv", ["verify_corpus.py", "--reuse"]),
                patch.object(corpus, "v8_validate", side_effect=AssertionError("started validation")),
            ):
                for reason in ("missing", "SHA-256", "unexpected"):
                    with self.subTest(reason=reason), contextlib.redirect_stderr(io.StringIO()) as err:
                        with self.assertRaises(SystemExit):
                            corpus.main()
                        self.assertIn(reason, err.getvalue())
                    if reason == "SHA-256":
                        (root / "moon-extra.wasm").touch()
                    for path in fixtures[2:]:
                        (own / path.name).touch()

    def test_historical_provenance_and_fresh_hashes(self):
        pinned = json.loads(Path(corpus.__file__).with_name("w10-inputs.json").read_text(encoding="utf-8"))
        self.assertEqual(len(pinned["inputs"]), 10)
        self.assertTrue(pinned["projects"]["moon-zk"]["dirty"])
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in pinned["inputs"]:
                if name.startswith("moon-"):
                    (root / name).touch()
            manifest = root / "inputs.json"
            manifest.write_text(json.dumps(pinned["projects"]), encoding="utf-8")
            _, fresh, _ = corpus.checked_inputs(root, corpus.PROBES, historical=False)
            self.assertNotEqual(fresh, pinned["inputs"])
            original = corpus.sha256
            with patch.object(corpus, "sha256", side_effect=lambda p: (
                pinned["inputs"][p.name] if p.parent == root else original(p)
            )):
                _, historical, _ = corpus.checked_inputs(root, corpus.PROBES, historical=True)
                self.assertEqual(historical, pinned["inputs"])
                pinned["projects"]["moon-zk"]["dirty"] = False
                manifest.write_text(json.dumps(pinned["projects"]), encoding="utf-8")
                with self.assertRaisesRegex(ValueError, "provenance"):
                    corpus.checked_inputs(root, corpus.PROBES, historical=True)

    def test_rotating_timing_excludes_warmup(self):
        import benchmark_rotating as timing

        names = ["a", "b", "c"]
        orders = list(timing.rotations(names, 5))
        self.assertEqual(["".join(order) for order in orders], ["abc", "bca", "cab", "abc", "bca"])
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "out.wasm"
            clock = [t for i in range(1, 19) for t in (0, i)]
            with (
                patch.object(timing, "run", side_effect=lambda name: output.write_bytes(b"x")) as run,
                patch.object(timing.time, "perf_counter", side_effect=clock),
                patch.object(timing, "breakdown", return_value={"custom_bytes": 0, "core_bytes": 1}) as inspect,
            ):
                results = timing.measure_rotating({k: k for k in names}, output, orders, inspector="cli")
            self.assertEqual(inspect.call_count, len(names))
            self.assertEqual(results["a"]["core_bytes"], 1)
            self.assertEqual([c.args[0] for c in run.call_args_list], names + sum(orders, []))
            self.assertEqual(results["a"]["samples"]["wall_ms"], [4000, 9000, 11000, 13000, 18000])
            self.assertEqual(results["a"]["medians"]["wall_ms"], 11000)

    def test_rotation_rejects_same_size_different_bytes(self):
        import benchmark_rotating as timing

        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "out.wasm"
            data = iter([b"a", b"b"])
            with patch.object(timing, "run", side_effect=lambda _: output.write_bytes(next(data))):
                with self.assertRaisesRegex(ValueError, "SHA-256"):
                    timing.measure_rotating({"a": "a"}, output, [["a"]])

    def assert_rejected(self, entry, args, message):
        with patch.object(sys, "argv", ["demo", *map(str, args)]), contextlib.redirect_stderr(io.StringIO()) as err:
            with self.assertRaises(SystemExit) as stop:
                entry()
            self.assertEqual(stop.exception.code, 2)
            self.assertIn(message, err.getvalue())

    def test_reuse_requires_six_cli_fixtures_before_validation(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(corpus, "checked_inputs", return_value=([], {}, {})),
            patch.object(corpus.shutil, "which", side_effect=AssertionError("started tool checks")),
        ):
            self.assert_rejected(corpus.main, ["--reuse", "--projects-dir", tmp, "--out", Path(tmp) / "report.json"],
                                 "MutexPeterson.tla")

    def test_protect_build_and_report_paths(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(corpus, "build_project", side_effect=AssertionError("started build")),
            patch.object(corpus, "checked_inputs", side_effect=AssertionError("started verification")),
            patch.object(corpus.shutil, "which", side_effect=AssertionError("started tool checks")),
        ):
            root = Path(tmp)
            old = root / "archive"
            old.mkdir()
            for name in ("inputs.json", "results.json", "moon-tla-wasm.wasm", "replay.json"):
                (old / name).touch()
                with self.subTest(existing=name):
                    self.assert_rejected(corpus.main, ["--reuse", "--corpus-dir", old, "--out", old / name], "new file")
            with self.subTest(default=True):
                self.assert_rejected(corpus.main, ["--reuse", "--corpus-dir", old], "new file")
            with self.subTest(custom_build=True):
                self.assert_rejected(corpus.main, ["--build-only", "--corpus-dir", old], "empty")
            fresh = root / "fresh"
            for name in ("inputs.json", "moon-pprof-wasm-gc.wasm", "other.wasm", "inputs.json/r.json", "moon-tla-wasm.wasm/r.json"):
                with self.subTest(planned=name):
                    self.assert_rejected(corpus.main, ["--corpus-dir", fresh, "--out", fresh / name], "report")
            with self.subTest(ancestor=True):
                self.assert_rejected(corpus.main, ["--corpus-dir", fresh / "dir", "--out", fresh], "report")
            self.assertFalse(fresh.exists())

    def test_missing_tools_before_build(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(corpus.shutil, "which", return_value=None),
            patch.object(corpus, "read_cli_fixtures", return_value={}),
            patch.object(corpus, "build_project", side_effect=AssertionError("started build")),
        ):
            dest = Path(tmp) / "new"
            self.assert_rejected(corpus.main, ["--corpus-dir", dest], "wasm-opt")
            self.assertFalse(dest.exists())

    def test_rotation_rejects_same_binary(self):
        import benchmark_rotating as timing
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(timing, "checked_inputs", return_value=([], {}, {})),
            patch.object(timing.shutil, "which", return_value=__file__),
            patch.object(timing, "run", side_effect=AssertionError("started timing setup")),
        ):
            cli = Path(tmp) / "cli"
            cli.write_bytes(Path(__file__).read_bytes())
            for current in (cli, __file__):
                self.assert_rejected(timing.main, ["--baseline-cli", cli, "--current-cli", current,
                                                   "--out", Path(tmp) / "report.json"], "distinct")

    def test_i64_stores_vary_upper_word(self):
        import re
        import verify_array_literals as arrays
        values = [int(v, 0) for v in re.findall(r"i64\.const (\S+) array.set", arrays.array_module("i64"))]
        self.assertTrue(any(v > 2**32 for v in values))
        self.assertTrue(any(v < -2**32 for v in values))

    def test_wrong_version_before_build(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(corpus.shutil, "which", return_value=__file__),
            patch.object(corpus, "read_cli_fixtures", return_value={}),
            patch.object(corpus, "run") as tool,
            patch.object(corpus, "build_project", side_effect=AssertionError("started build")),
        ):
            tool.return_value.stdout = "wasm-opt version 133 (malformed"
            self.assert_rejected(corpus.main, ["--corpus-dir", tmp], "v133")

    def test_build_only_skips_runtime_and_comparison_dependencies(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(corpus, "read_cli_fixtures", side_effect=AssertionError("read fixtures")),
            patch.object(corpus.shutil, "which", side_effect={"moon": "moon", "git": "git"}.get),
            patch.object(corpus, "build_project", return_value={}) as build,
            patch.object(corpus, "checked_inputs", return_value=([], {}, {})),
            patch.object(sys, "argv", ["demo", "--build-only", "--projects-dir", tmp,
                                       "--corpus-dir", str(Path(tmp) / "build")]),
        ):
            for name in corpus.PROBES:
                (Path(tmp) / name).mkdir()
            corpus.main()
            self.assertEqual(build.call_count, len(corpus.PROBES))
            self.assertTrue((Path(tmp) / "build" / "inputs.json").is_file())

    def test_build_only_rejects_missing_moon_or_project_before_writes(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(corpus, "build_project", side_effect=AssertionError("started build")),
        ):
            dest = Path(tmp) / "build"
            args = ["--build-only", "--projects-dir", tmp, "--corpus-dir", dest]
            for missing, message in (("moon", "moon"), (None, "moon-tla")):
                with self.subTest(missing=missing), patch.object(
                    corpus.shutil, "which", side_effect=lambda n: None if n == missing else n
                ):
                    self.assert_rejected(corpus.main, args, message)
                    self.assertFalse(dest.exists())

    def test_reuse_without_moon_build_cli(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(corpus, "checked_inputs", return_value=([], {}, {})),
            patch.object(corpus, "read_cli_fixtures", return_value={}),
            patch.object(corpus.shutil, "which", side_effect=lambda n, **kw: {"moon": None, "main": __file__}.get(n, n)),
            patch.object(corpus, "run") as run,
            patch.object(corpus, "binaryen_feature_flags", return_value=[]),
            patch.object(sys, "argv", ["demo", "--reuse", "--out", str(Path(tmp) / "out.json")]),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            run.return_value.stdout = "wasm-opt version 133"
            corpus.main()
            report = json.loads(Path(tmp, "out.json").read_text(encoding="utf-8"))
            self.assertEqual(report["cli_sha256"], corpus.sha256(Path(__file__)))
            self.assertNotIn(["moon", "version"], [call.args[0] for call in run.call_args_list])
