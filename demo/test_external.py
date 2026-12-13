"""Offline checks for the opt-in external application corpus."""

import hashlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import verify_external as external


class ExternalInputsTest(unittest.TestCase):
    def test_download_requires_opt_in_and_exact_bytes(self):
        name = "playground.wasm"
        data = b"frozen deployment"
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(external, "SHA256", {name: hashlib.sha256(data).hexdigest()}),
            patch.object(external, "urlopen") as fetch,
        ):
            folder = Path(tmp)
            path = folder / name
            with self.assertRaises(FileNotFoundError):
                external.fetch_inputs(folder, False)
            fetch.assert_not_called()
            fetch.return_value = io.BytesIO(b"new deployment")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                external.fetch_inputs(folder, True)
            self.assertFalse(path.exists())
            fetch.return_value = io.BytesIO(data)
            self.assertEqual(external.fetch_inputs(folder, True), [path])
            self.assertEqual(path.read_bytes(), data)

            fetch.reset_mock()
            self.assertEqual(external.fetch_inputs(folder, False), [path])
            path.write_bytes(b"replaced")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                external.fetch_inputs(folder, True)
            fetch.assert_not_called()
            self.assertEqual(path.read_bytes(), b"replaced")

    def test_no_overwrite_or_wrong_version_before_download(self):
        import contextlib
        import sys
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(external.shutil, "which", return_value=__file__),
            patch.object(external, "run", return_value="wasm-opt version 132"),
            patch.object(external, "fetch_inputs", side_effect=AssertionError("started download")),
        ):
            folder = Path(tmp)
            for out, message in ((Path(__file__), "new file"), (folder / "new.json", "v133")):
                with (
                    self.subTest(out=out),
                    patch.object(sys, "argv", ["demo", "--out", str(out), "--download"]),
                    contextlib.redirect_stderr(io.StringIO()) as err,
                ):
                    with self.assertRaises(SystemExit):
                        external.main()
                    self.assertIn(message, err.getvalue())

    def test_source_archives_are_checked_before_build(self):
        with patch.object(external, "run", side_effect=AssertionError("started build")):
            for name in external.BUILDS:
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, "archive SHA-256"):
                    external.build_input(name, b"wrong source")

    def test_section_totals_exclude_all_custom_sections(self):
        info = {"defined_func_count": 1, "sections": [
            {"name": "custom:license", "bytes": 15},
            {"name": "custom:license", "bytes": 12},
            {"name": "custom:producers", "bytes": 10},
            {"name": "code", "bytes": 30},
        ]}
        with tempfile.TemporaryDirectory() as tmp, patch.object(external, "run", return_value=json.dumps(info)):
            path = Path(tmp) / "example.wasm"
            path.write_bytes(bytes(75))
            result = external.breakdown("cli", path)
            self.assertEqual(result["sections"]["custom:license"], 27)
            self.assertEqual(result["core_bytes"], 38)
            path.write_bytes(bytes(74))
            with self.assertRaisesRegex(ValueError, "accounting mismatch"):
                external.breakdown("cli", path)
