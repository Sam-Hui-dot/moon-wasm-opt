"""Run WASI 0.2 commands in fresh Wasmtime processes, including split/repacked controls."""

import argparse
from dataclasses import dataclass
import hashlib
from http.client import HTTPException
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import tempfile
import time
from urllib.request import urlopen

from benchmark_component import measure, module_ranges, split_optimize, validate
from component_fixtures import PRESETS, assemble, cli_shell, map_cores, shim_exports, tools
from component_runtime import digest
from corpus_utils import require_v133
from verify_oracle import FIXTURES, OUT, binaryen_feature_flags, run, v8_validate
from wasi_sections import markdown, profile

VERSION = "52.0.1"
ADAPTER = "e4ce74157b24d8cfee1c110bf43fa4b036c61483796f7fe6311d42bd818128a6"
REV = "403749ff39e0dfbbee107d16f784595c16dfcae2"
LICENSE = "c46f033d017a5af71a1de0105ec56c41bd47f81a0bbdf779fffe316336dc7c1f"
UPSTREAM = {
    "wazero-cli": ("examples/cli/testdata/cli.wasm",
                   "9711d9a500ebac809399d03d44f8e614461e25f9cf7854a874c6681187849db5"),
    "wazero-cat": ("imports/wasi_snapshot_preview1/example/testdata/cargo-wasi/cat.wasm",
                   "302f6c5bf63d29c0eb0f894a241e7f373dc277adc0ae97359edb0fbab0746176"),
}
SOURCE = {"revision": REV, "license": "Apache-2.0", "license_sha256": LICENSE,
          "cores": {k: v[1] for k, v in UPSTREAM.items()}}
HELP = "cfff44bf2e82976748b7125e0342f732ae6a5a9baaad05570abcd529dab4b08b"
DEMO = Path(__file__).parent
# Wasmtime v52.0.1 src/commands/run.rs maps traps to the platform abort status.
TRAP_EXIT = 3 if os.name == "nt" else 128 + signal.SIGABRT
LEGACY = "wasi-cli"
COMMAND = "wasi-cli-command"


@dataclass(frozen=True)
class Case:
    name: str
    args: tuple = ()
    env: str = ""
    stdin: bytes = b""
    stdout: bytes = b""
    stderr: bytes = b""
    code: int = 0


BLOCK = b"a\x00b\xff\r\n" * 400
CASES = {
    "wazero-cli": (Case("add", ("20", "22"), stdout=b"result: 42\n"),
                   Case("subtract", ("-sub", "3", "9"), stdout=b"result: -6\n"),
                   Case("invalid", ("x", "5"), stdout=b"bad arguments\n", code=1)),
    "wazero-cat": (Case("binary", ("/data/block",), stdout=BLOCK),
                   Case("concat", ("/data/text", "/data/block"), stdout="月\n".encode() + BLOCK),
                   Case("missing", ("/data/missing",),
                        stderr=b"error opening: /data/missing: No such file or directory\n", code=1)),
    COMMAND: (Case("help", ("--help",)), Case("unknown", ("unknown-command",), code=1),
              Case("absent", code=1)),
    "wasi-context": (
        Case("ascii", ("--arg", "two words"), "MODE=alpha", stdout=b"MODE=alpha\ntwo words\n"),
        Case("utf8", ("--arg", "月"), "MODE=β", stdout="MODE=β\n月\n".encode()),
        Case("missing-env", ("--arg", "x"), stderr=b"missing environment\n", code=1),
        Case("bad-flag", ("--bad", "x"), "MODE=x", stderr=b"expected --arg VALUE\n", code=1)),
    "wasi-filter": (Case("text", stdin=b"aZ\n", stdout=b"AZ\n"),
                    Case("binary", stdin=BLOCK, stdout=BLOCK.upper()),
                    Case("eof", stderr=b"empty input\n", code=1)),
}
VARIANTS = ["baseline", *(t + p for t in ("moon", "split") for p in PRESETS)]


def cached_download(url, path, expected):
    if path.is_file():
        if digest(path) != expected:
            raise ValueError(f"{path.name}: cached hash mismatch (SHA-256)")
        return path

    path.parent.mkdir(parents=True, exist_ok=True)
    for attempt in range(3):
        try:
            with urlopen(url, timeout=90) as response:
                data = response.read()
            break
        except (OSError, HTTPException):
            if attempt == 2:
                raise
            time.sleep(2 ** attempt)

    with tempfile.TemporaryDirectory(dir=path.parent) as staging:
        tmp = Path(staging) / path.name
        tmp.write_bytes(data)
        if digest(tmp) != expected:
            raise ValueError(f"{path.name}: download hash mismatch (SHA-256)")
        tmp.replace(path)
    return path


def adapter():
    name = "wasi_snapshot_preview1.command.wasm"
    url = f"https://github.com/bytecodealliance/wasmtime/releases/download/v{VERSION}/{name}"
    return cached_download(url, OUT / "wasmtime" / VERSION / name, ADAPTER)


def fetch_guest(relative, expected):
    url = f"https://raw.githubusercontent.com/wazero/wazero/{REV}/{relative}"
    return cached_download(url, OUT / "wazero" / REV / Path(relative).name, expected)


def commands(tool, work):
    core = FIXTURES / "moonbit-self-cli-wasm.wasm"
    implemented = {"args_get", "string_array_read_string", "string_read_char",
                   "fd_write", "proc_exit", "runtime/exit"}
    stubs, _ = shim_exports(tool, core, implemented)
    host = (DEMO / "wasi-cli.wat").read_text(encoding="utf-8").replace(";; STUBS", stubs)
    paths = {COMMAND: assemble(tool, work, COMMAND, host, [None, None, core, None])}
    fetch_guest("LICENSE", LICENSE)
    guests = {n: DEMO / (n + ".wat") for n in ("wasi-context", "wasi-filter")}
    guests.update({n: fetch_guest(*pin) for n, pin in UPSTREAM.items()})
    for name, guest in guests.items():
        paths[name] = work / (name + ".wasm")
        run([tool, "component", "new", guest,
             "--adapt", f"wasi_snapshot_preview1={adapter()}", "-o", paths[name]])
    return paths


def versions(parser, tool):
    version = run(["wasmtime", "--version"]).stdout.strip()
    if version.split()[:2] != ["wasmtime", VERSION]:
        parser.error(f"expected wasmtime {VERSION}, found {version}")
    binaryen = run(["wasm-opt", "--version"]).stdout.strip()
    require_v133(parser, binaryen)
    return {"wasmtime": version, "upstream": SOURCE, "wasm_tools": run([tool, "--version"]).stdout.strip(),
            "adapter_sha256": ADAPTER, "binaryen": binaryen, "flags": binaryen_feature_flags("wasm-opt")}


def observation(code, out, err):
    return {"exit_code": code, "stdout_bytes": len(out), "stderr_bytes": len(err),
            "stdout_sha256": hashlib.sha256(out).hexdigest(), "stderr_sha256": hashlib.sha256(err).hexdigest()}


def expected(name, case):
    result = observation(case.code, case.stdout, case.stderr)
    if name == COMMAND:
        result.update(stdout_bytes=479, stdout_sha256=HELP)
    return result


def execute(name, path):
    with tempfile.TemporaryDirectory() as tmp:
        preopen = []
        if name == "wazero-cat":
            (Path(tmp) / "block").write_bytes(BLOCK)
            (Path(tmp) / "text").write_bytes("月\n".encode())
            preopen = ["--dir", f"{tmp}::/data"]
        return run_cases(name, path, preopen)


def wasmtime_env():
    env = os.environ.copy()
    for key in ("WASMTIME_LOG", "RUST_LOG", "RUST_BACKTRACE", "RUST_LIB_BACKTRACE", "WASMTIME_BACKTRACE_DETAILS"):
        env.pop(key, None)
    return env


def run_cases(name, path, preopen):
    results = {}
    for case in CASES[name]:
        env = ["--env", case.env] if case.env else []
        proc = subprocess.run(["wasmtime", "run", *preopen, *env, path, *case.args], input=case.stdin,
                              env=wasmtime_env(), capture_output=True, timeout=60)
        results[case.name] = (proc.returncode, proc.stdout, proc.stderr)
    return results


def check_cases(name, results, baseline):
    records = {}
    for case in CASES[name]:
        value = results[case.name]
        records[case.name] = observation(*value)
        if value != baseline[case.name] or records[case.name] != expected(name, case):
            raise ValueError(f"{name}/{case.name}: exit {value[0]}, stdout {value[1][:80]!r}, "
                             f"stderr {value[2][:200]!r}")
    return records


def trap(path):
    # Diagnostics include varying instruction offsets. This historical shell
    # has no WASI run interface and is never counted as a command success.
    result = subprocess.run(["wasmtime", "run", "--invoke", "run()", path], input=b"",
                            env=wasmtime_env(), capture_output=True, timeout=60)
    if (result.returncode != TRAP_EXIT or result.stdout or
            b"wasm trap: wasm `unreachable` instruction executed" not in result.stderr):
        raise ValueError(f"unexpected shim outcome: {result.returncode} {result.stderr[:200]!r}")
    return {"trap": "unreachable", "exit_code": result.returncode}


def timings(cli, previous, tool, source, work, flags):
    clis = {"moon": cli, "w25": previous}
    methods = [*clis, "split"]
    count = len(module_ranges(tool, source))
    wit = validate(tool, source)
    rows, batch = {}, {}
    for j, preset in enumerate(PRESETS):
        orders = []
        for i in range(4):
            k = (i + j) % 3
            orders.append(methods[k:] + methods[:k])
        data = measure(clis, tool, "wasm-opt", flags, source, preset, work, wit, orders, batch, count)
        for method, row in data.items():
            row["profile"] = profile(batch[method + preset].read_bytes())
        rows[preset] = {**data, "orders": orders}
    return rows, batch


def matrix(cli, tool, work, info, previous=None, save=None):
    flags = info["flags"]
    core = FIXTURES / "moonbit-self-cli-wasm.wasm"
    paths = commands(tool, work)
    paths[LEGACY] = assemble(tool, work, LEGACY, cli_shell(tool, core), [None, core])
    rows = {}
    for name, source in paths.items():
        rows[name] = variants = {}
        batch = {}
        if previous and name != LEGACY:
            info["timings"][name], batch = timings(cli, previous, tool, source, work, flags)
            if save:
                for preset in PRESETS:
                    shutil.copyfile(batch["w25" + preset], save / f"{name}-w25{preset}.wasm")
        for key in VARIANTS:
            path = work / f"{name}-{key}.wasm"
            if key == "baseline":
                path = source
            elif key in batch:
                path = batch[key]
            elif key.startswith("moon"):
                run([cli, "opt-component", source, key[4:], "--out", path])
            else:
                split_optimize("wasm-opt", flags, source, key[5:], path, work, tool)
            run([cli, "component", "validate", path])
            # The top-level validate subcommand accepts Core binaries only.
            # Apply it to every embedded module as well as validating the package.
            def validate_core(raw):
                module = work / "validate-core.wasm"
                module.write_bytes(raw)
                run([cli, "validate", module])
                v8_validate(module)
                return raw

            map_cores(path.read_bytes(), validate_core)
            wit = validate(tool, path)
            if key == "baseline":
                reference = wit
                if name != LEGACY and not re.search(r"export wasi:cli/run@0\.2\.\d+;", wit):
                    raise ValueError(f"{name}: missing WASI 0.2 run export")
            if wit != reference:
                raise ValueError(f"{name}/{key}: WIT changed")
            if name == LEGACY:
                records = trap(path)
            else:
                actual = execute(name, path)
                if key == "baseline":
                    baseline = actual
                records = check_cases(name, actual, baseline)
            if save:
                shutil.copyfile(path, save / f"{name}-{key}.wasm")
            variants[key] = {"bytes": path.stat().st_size, "sha256": digest(path),
                             "validated": ["component validate", "validate", "wasm-tools", "V8"], "observed": records}
            print(name, key, path.stat().st_size, "OK", flush=True)
    return rows


def replay(directory):
    """Re-execute the exact validated binaries under a second OS."""
    version = run(["wasmtime", "--version"]).stdout.strip()
    if version.split()[:2] != ["wasmtime", VERSION]:
        raise ValueError(version)
    results = {}
    for name in [*CASES, LEGACY]:
        rows = results[name] = {}
        for key in VARIANTS:
            path = directory / f"{name}-{key}.wasm"
            if name == LEGACY:
                records = trap(path)
            else:
                actual = execute(name, path)
                if key == "baseline":
                    baseline = actual
                records = check_cases(name, actual, baseline)
            rows[key] = {"sha256": digest(path), "observed": records}
            print(name, key, "OK", flush=True)
    return {"platform": platform.system(), "wasmtime": version, "results": results}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT / "wasmtime-results.json")
    parser.add_argument("--baseline-cli", type=Path, help="Time W25, current and split in rotation")
    parser.add_argument("--save", type=Path, help="Save validated binaries under demo/out for OS replay")
    parser.add_argument("--replay", type=Path, help="Only run saved binaries on this host")
    args = parser.parse_args()
    if args.replay:
        if args.out.resolve() == OUT / "wasmtime-results.json" or args.save or args.baseline_cli:
            parser.error("replay needs its own --out and no build options")
        args.out.write_text(json.dumps(replay(args.replay), indent=2) + "\n", encoding="utf-8")
        return
    if args.save:
        if OUT not in args.save.resolve().parents:
            parser.error("use a directory below demo/out")
        args.save.mkdir(parents=True, exist_ok=True)
    cli, tool = tools(parser)
    info = versions(parser, tool)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        info.update(platform=platform.system(), cli_sha256=digest(Path(cli)))
        if args.baseline_cli:
            info.update(baseline_sha256=digest(args.baseline_cli), timings={})
        info["results"] = matrix(cli, tool, Path(tmp), info, args.baseline_cli, args.save)
    if args.baseline_cli:
        (OUT / "wasi-sections.md").write_text(markdown(info["timings"]), encoding="utf-8")
    args.out.write_text(json.dumps(info, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
