"""Run WASI 0.2 commands in fresh Wasmtime processes, including split/repacked controls."""

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
from urllib.request import urlopen

from benchmark_component import split_optimize, validate
from component_fixtures import PRESETS, assemble, cli_shell, map_cores, shim_exports, tools
from component_runtime import digest
from corpus_utils import require_v133
from verify_oracle import FIXTURES, OUT, binaryen_feature_flags, run

VERSION = "52.0.1"
ADAPTER = "e4ce74157b24d8cfee1c110bf43fa4b036c61483796f7fe6311d42bd818128a6"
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


def adapter():
    name = "wasi_snapshot_preview1.command.wasm"
    path = OUT / name
    if not path.is_file():
        url = f"https://github.com/bytecodealliance/wasmtime/releases/download/v{VERSION}/{name}"
        with urlopen(url, timeout=90) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != ADAPTER:
            raise ValueError("adapter download hash mismatch")
        path.write_bytes(data)
    if digest(path) != ADAPTER:
        raise ValueError("cached adapter hash mismatch")
    return path


def commands(tool, work):
    core = FIXTURES / "moonbit-self-cli-wasm.wasm"
    implemented = {"args_get", "string_array_read_string", "string_read_char",
                   "fd_write", "proc_exit", "runtime/exit"}
    stubs, _ = shim_exports(tool, core, implemented)
    host = (DEMO / "wasi-cli.wat").read_text(encoding="utf-8").replace(";; STUBS", stubs)
    paths = {COMMAND: assemble(tool, work, COMMAND, host, [None, None, core, None])}
    for name in ("wasi-context", "wasi-filter"):
        paths[name] = work / (name + ".wasm")
        run([tool, "component", "new", DEMO / (name + ".wat"),
             "--adapt", f"wasi_snapshot_preview1={adapter()}", "-o", paths[name]])
    return paths


def versions(parser, tool):
    version = run(["wasmtime", "--version"]).stdout.strip()
    if version.split()[:2] != ["wasmtime", VERSION]:
        parser.error(f"expected wasmtime {VERSION}, found {version}")
    binaryen = run(["wasm-opt", "--version"]).stdout.strip()
    require_v133(parser, binaryen)
    return {"wasmtime": version, "wasm_tools": run([tool, "--version"]).stdout.strip(),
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
    results = {}
    for case in CASES[name]:
        env = ["--env", case.env] if case.env else []
        proc = subprocess.run(["wasmtime", "run", *env, path, *case.args], input=case.stdin,
                              capture_output=True, timeout=60)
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
                            capture_output=True, timeout=60)
    if (result.returncode != TRAP_EXIT or result.stdout or
            b"wasm trap: wasm `unreachable` instruction executed" not in result.stderr):
        raise ValueError(f"unexpected shim outcome: {result.returncode} {result.stderr[:200]!r}")
    return {"trap": "unreachable", "exit_code": result.returncode}


def matrix(cli, tool, work, flags):
    core = FIXTURES / "moonbit-self-cli-wasm.wasm"
    paths = commands(tool, work)
    paths[LEGACY] = assemble(tool, work, LEGACY, cli_shell(tool, core), [None, core])
    rows = {}
    for name, source in paths.items():
        rows[name] = variants = {}
        for key in VARIANTS:
            path = work / f"{name}-{key}.wasm"
            if key == "baseline":
                path = source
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
            variants[key] = {"bytes": path.stat().st_size, "sha256": digest(path),
                             "validated": ["component validate", "validate", "wasm-tools"], "observed": records}
            print(name, key, path.stat().st_size, "OK", flush=True)
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT / "wasmtime-results.json")
    args = parser.parse_args()
    cli, tool = tools(parser)
    info = versions(parser, tool)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        info.update(cli_sha256=digest(Path(cli)), results=matrix(cli, tool, Path(tmp), info["flags"]))
    args.out.write_text(json.dumps(info, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
