"""Shared guards for corpus verification and timing reports."""

import json
import re


def require_v133(parser, version):
    if not re.fullmatch(r"wasm-opt version 133(?: \([^()\r\n]+\))?", version):
        parser.error(f"expected Binaryen v133, found {version}")


def check_report(parser, path):
    if path.exists() or path.is_symlink() or path.suffix.lower() == ".wasm":
        parser.error(f"report must be a new file outside the Wasm inputs: {path}")
    if any(parent.exists() and not parent.is_dir() for parent in path.parents):
        parser.error(f"invalid report directory: {path.parent}")


def write_report(path, report):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("x", encoding="utf-8") as f:
        json.dump(report, f, indent=2)
        f.write("\n")
