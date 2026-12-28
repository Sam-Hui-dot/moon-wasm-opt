"""Pinned jco toolchain and intact third-party Component Model fixtures."""

import hashlib
import json
import shutil
import subprocess
from pathlib import Path
from urllib.request import urlopen

from verify_oracle import OUT, run

JCO = "1.44.0"
REV = "c9ce440d506442098c0b360d6fec70091e934771"
BASE = f"https://raw.githubusercontent.com/bytecodealliance/jco/{REV}/packages/jco-transpile"
LICENSE = "268872b9816f90fd8e85db5a28d33f8150ebb8dd016653fb39ef1f94f2686bc5"
PINS = {
    "adder": "0cc8e6d9070606467e47c118957e68a1c219c8964634ee7651056f1b70b1b8d5",
    "strings": "e52ce36afdbc366acf212ae6d6abc3725d2f4c69fd824bbb9748f9b72afca2a7",
    "lists": "41bdea64394a688e85939fa6ac11616345e33acc54276f0df1a275cca70be826",
    "resources": "691b78bbe1f8306c189f223d1778a8724f53226494b9ada37ae702792130c3d2",
}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def upstream():
    directory = OUT / "upstream"
    directory.mkdir(exist_ok=True)

    def fetch(name, relative, expected):
        path = directory / name
        if not path.exists():
            with urlopen(f"{BASE}/{relative}", timeout=60) as response:
                data = response.read()
            if hashlib.sha256(data).hexdigest() != expected:
                raise ValueError(f"{name}: download SHA-256 mismatch")
            path.write_bytes(data)
        if digest(path) != expected:
            raise ValueError(f"{name}: cached SHA-256 mismatch")
        return path

    fetch("LICENSE", "LICENSE", LICENSE)
    return {n: fetch(n + ".wasm", f"test/fixtures/components/runtime/{n}.component.wasm", h)
            for n, h in PINS.items()}


def install():
    version = run(["node", "-v"]).stdout.strip()
    npm = shutil.which("npm.cmd") or shutil.which("npm")
    if not npm or not version.startswith("v24."):
        raise RuntimeError("Node 24 and npm required")
    directory = OUT / "jco"
    directory.mkdir(exist_ok=True)
    for filename in ("package.json", "package-lock.json"):
        shutil.copyfile(Path(__file__).with_name("jco") / filename, directory / filename)
    # npm ci verifies the tarballs against the checked-in SRI digests, including
    # the platform-specific optional dependencies. Never run install hooks.
    run([npm, "ci", "--ignore-scripts", "--no-audit", "--no-fund", "--prefer-offline",
         "--cache", OUT / "npm-cache"], cwd=directory)
    lib = directory / "node_modules/@bytecodealliance/jco"
    if json.loads((lib / "package.json").read_text(encoding="utf-8"))["version"] != JCO:
        raise ValueError("unexpected jco version")
    return {"node": version, "jco": JCO, "jco_lock_sha256": digest(directory / "package-lock.json")}


def execute(work, batches, *, capture_errors=False):
    """Batch transpilation only. Instantiate a fresh component for each file."""
    manifest = work / "runtime.json"
    manifest.write_text(json.dumps({k: {v: str(p.resolve()) for v, p in group.items()}
                                    for k, group in batches.items()}), encoding="utf-8")
    runner = Path(__file__).with_suffix(".mjs")
    result = subprocess.run(["node", runner, manifest.resolve()], timeout=240, check=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE if capture_errors else None,
                            encoding="utf-8", errors="replace")
    data = json.loads(result.stdout)
    if data.keys() != batches.keys():
        raise ValueError("missing runtime fixture")
    for name, paths in batches.items():
        if data[name]["hashes"] != {k: digest(v) for k, v in paths.items()}:
            raise ValueError(f"{name}: incomplete execution matrix")
    return data
