"""Build sibling MoonBit projects and benchmark, validate, and execute the corpus."""

import argparse
import hashlib
import json
import os
import platform
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

from corpus_utils import check_report, require_v133, write_report
from benchmark import inspect, measure
from verify_oracle import (
    FIXTURES, OUT, ROOT, binaryen_feature_flags, find_wasi_runner, run,
    v8_validate, verify_kernel_equivalence, verify_self_gc_equivalence,
    verify_wasi_equivalence,
)


CORPUS = OUT / "corpus"
PRESETS = ("-O1", "-O2", "-Oz")
PROBES = {
    "moon-tla": """
#export_name("corpus_probe")
pub fn corpus_probe(seed : Int32) -> Int32 {
  let tla =
    #|---- MODULE Counter ----
    #|EXTENDS Integers
    #|CONSTANT LIMIT
    #|VARIABLE x
    #|Init == x = 0
    #|Next == /\\ x < LIMIT /\\ x' = x + 1
    #|Inv == x <= LIMIT
    #|====
  let cfg = "CONSTANT LIMIT = " + seed.to_string() +
    "\\nINIT Init\\nNEXT Next\\nINVARIANT Inv\\n"
  let result = try! @project.check_spec_sources(
    tla,
    cfg,
    options=@project.check_options(check_deadlock=Some(false)),
  )
  result.distinct_states * 97 + result.transitions + result.status_text.length()
}
""",
    "moon-zk": """
#export_name("corpus_probe")
pub fn corpus_probe(seed : Int32) -> Int32 {
  let (circuit, witness) = try! @project.circuit_cubic(@project.Fr::from_int(seed))
  let h = try! @project.compute_qap_h(circuit, witness)
  let s = @project.G1Affine::generator().scalar_mul(witness[1]).to_affine()
  let bytes = s.to_eip196_bytes()
  let mut checksum = h.length()
  for b in bytes {
    checksum = checksum * 31 + b.to_int()
  }
  checksum
}
""",
    "moon-pprof": """
#export_name("corpus_probe")
pub fn corpus_probe(seed : Int32) -> Int32 {
  let stacks = "root;parse " + seed.to_string() + "\\nroot;emit 9\\nroot;emit;copy 3\\n"
  let original = try! @project.from_folded_stacks(stacks)
  let profile = try! @project.decode_any_profile(@project.encode_profile(original, gzip=true))
  let top = try! @project.compute_top(profile)
  top.total.to_int() * 97 + top.entries.length()
}
""",
}


def build_project(project, tmp, destination):
    mirror = tmp / project.name
    mirror.mkdir()
    files = run(["git", "-C", str(project), "ls-files", "-z", "--cached",
                 "--others", "--exclude-standard"]).stdout.split("\0")
    digest = hashlib.sha256()
    for rel in sorted(set(files) - {""}):
        path = Path(rel)
        source = project / path
        if path.suffix not in {".mbt", ".pkg", ".mod", ".c", ".h", ".json"} or not source.is_file():
            continue
        if path.name.endswith("_test.mbt") or path.name.endswith("_wbtest.mbt"):
            continue
        if path.parent not in {Path("."), Path("cmd/main")}:
            continue
        dest = mirror / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        content = source.read_bytes()
        dest.write_bytes(content)
        digest.update(rel.encode("utf-8") + b"\0" + hashlib.sha256(content).digest())
    deps = project / ".mooncakes"
    if deps.is_dir():
        shutil.copytree(deps, mirror / ".mooncakes")
    probe = mirror / "corpus_probe"
    probe.mkdir()
    source = PROBES[project.name]
    (probe / "probe.mbt").write_text(source, encoding="utf-8")
    (probe / "moon.pkg").write_text(
        'import {\n  "Sam-Hui-dot/' + project.name + '" @project,\n}\n'
        'pkgtype(kind: "foreign_library")\n',
        encoding="utf-8",
    )
    digest.update(source.encode("utf-8"))
    provenance = {
        "revision": run(["git", "-C", str(project), "rev-parse", "HEAD"]).stdout.strip(),
        "dirty": bool(run(["git", "-C", str(project), "status", "--porcelain"]).stdout.strip()),
        "build_source_sha256": digest.hexdigest(),
    }
    variants = (("wasm", "cmd/main", "main"), ("wasm-gc", "corpus_probe", "corpus_probe"))
    for target, package, stem in variants:
        subprocess.run(
            ["moon", "build", "--release", "--target", target, package],
            cwd=mirror, env={**os.environ, "MOON_WORK": "off"}, check=True,
        )
        built = mirror / "_build" / target / "release" / "build" / package / f"{stem}.wasm"
        output = destination / f"{project.name}-{target}.wasm"
        shutil.copyfile(built, output)
        print(f"[BUILT] {output.name} {output.stat().st_size:,} B")
    return provenance


CLI_FIXTURES = {
    "moon-tla": ("demo/specs", ("MutexPeterson.tla", "MutexPeterson.cfg")),
    "moon-zk": ("demo/fixtures/snarkjs_external", ("verification_key.json", "public.json", "proof.json")),
    "moon-pprof": ("demo/fixtures", ("baseline-cpu.pb.gz",)),
}


def read_cli_fixtures(projects):
    return {
        name: {filename: (projects[name] / folder / filename).read_bytes() for filename in filenames}
        for name, (folder, filenames) in CLI_FIXTURES.items()
    }


def project_cli_cases(project, cwd, fixtures):
    for name, data in fixtures[project.name].items():
        (cwd / name).write_bytes(data)
    if project.name == "moon-tla":
        return [
            ["eval", "{x * x : x \\in 1..8}"],
            ["check", "MutexPeterson.tla", "--cfg", "MutexPeterson.cfg", "--format", "json", "--exit-zero"],
        ]
    if project.name == "moon-zk":
        return [
            ["inspect", "merkle_mimc", "--format", "json"],
            ["verify", "verification_key.json", "public.json", "proof.json"],
        ]
    name = "baseline-cpu.pb.gz"
    return [["top", name, "--format", "json"], ["folded", name]]


NODE_PROBE = """
const fs = require('node:fs');
const values = process.argv.slice(1).map(file => {
  const module = new WebAssembly.Module(fs.readFileSync(file));
  if (WebAssembly.Module.imports(module).length) throw Error('unexpected probe imports');
  const {corpus_probe} = new WebAssembly.Instance(module, {}).exports;
  return [1, 3, 8, 19].map(seed => corpus_probe(seed));
});
if (new Set(values[0]).size < 2) throw Error('probe produced a constant result');
if (JSON.stringify(values[0]) !== JSON.stringify(values[1])) throw Error(JSON.stringify(values));
console.log(JSON.stringify(values[0]));
"""


def verify_runtime(original, optimized, project, fixtures, *, require_identity):
    if original.name.startswith("moonbit-kernel-"):
        return verify_kernel_equivalence(
            original, optimized, optimized.name, require_identity=require_identity,
        )
    if original.name == "moonbit-self-lib-wasmgc.wasm":
        return verify_self_gc_equivalence(original, optimized, optimized.name)
    if original.name == "moonbit-self-cli-wasm.wasm":
        result = verify_wasi_equivalence(original, optimized)
        if result.startswith("SKIP"):
            raise RuntimeError(result)
        return result
    if original.name.endswith("-wasm-gc.wasm"):
        result = run(["node", "-e", NODE_PROBE, "--", str(original), str(optimized)])
        return f"4 V8 export calls {result.stdout.strip()}"

    host, runner = find_wasi_runner(original)
    if runner is None:
        raise RuntimeError(f"{original.name}: {host}")
    with tempfile.TemporaryDirectory(prefix="corpus-run-") as tmp:
        cwd = Path(tmp)
        cases = project_cli_cases(project, cwd, fixtures)
        for args in cases:
            before, after = [
                subprocess.run([*runner(path), *args], cwd=cwd, capture_output=True, timeout=90)
                for path in (original, optimized)
            ]
            if before.returncode != 0 or not before.stdout:
                raise RuntimeError(f"{original.name} {args}: original exit {before.returncode}, "
                                   f"stdout={before.stdout!r}, stderr={before.stderr!r}")
            if (before.returncode, before.stdout, before.stderr) != (
                after.returncode, after.stdout, after.stderr
            ):
                raise RuntimeError(f"{original.name} {args}: {host} output or exit status changed")
    return f"{len(cases)} CLI cases via {host}"


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def checked_inputs(directory, projects, *, historical):
    pinned = json.loads(Path(__file__).with_name("w10-inputs.json").read_text(encoding="utf-8"))
    expected = pinned["inputs"]
    siblings = {f"{name}-{target}.wasm": project for name, project in projects.items()
                for target in ("wasm", "wasm-gc")}
    inputs = []
    for root, pattern, own in ((FIXTURES, "moonbit-*.wasm", True), (directory, "*.wasm", False)):
        wanted = {name for name in expected if name.startswith("moonbit-") == own}
        names = {p.name for p in root.glob(pattern) if p.is_file()}
        if names != wanted:
            raise ValueError(f"{root}: missing: {sorted(wanted - names)}, "
                             f"unexpected: {sorted(names - wanted)}")
    for name in expected:
        if name.startswith("moonbit-"):
            inputs.append((FIXTURES / name, None))
        else:
            inputs.append((directory / name, siblings[name]))
    hashes = {p.name: sha256(p) for p, _ in inputs}
    for path, project in inputs:
        if (historical or project is None) and hashes[path.name] != expected[path.name]:
            raise ValueError(f"{path.name}: SHA-256 mismatch, expected {expected[path.name]}, "
                             f"got {hashes[path.name]}")
    provenance = json.loads((directory / "inputs.json").read_text(encoding="utf-8"))
    if historical and provenance != pinned["projects"]:
        raise ValueError("inputs.json: project provenance differs from W10")
    return inputs, hashes, provenance


def optimizer_command(executable, original, preset, output, *, binaryen_flags=None):
    if binaryen_flags is not None:
        return [str(executable), preset, *binaryen_flags, str(original), "-o", str(output)]
    return [str(executable), "opt", str(original), preset, "--out", str(output)]


def load_fixtures(parser, projects):
    try:
        return read_cli_fixtures(projects)
    except OSError as error:
        parser.error(f"CLI fixture unavailable under --projects-dir: {error}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--projects-dir", type=Path, default=ROOT.parent,
                        help="Parent of moon-tla, moon-zk and moon-pprof (CLI fixtures required even for --reuse)")
    parser.add_argument("--baseline-cli", type=Path, help="Optional pre-change native CLI")
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--reuse", action="store_true", help="Require exact W10 artifacts and provenance")
    parser.add_argument("--corpus-dir", type=Path, help="Defaults to corpus for W10, corpus-current for builds")
    parser.add_argument("--repeat", type=int, default=5)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.repeat < 1 or (args.build_only and args.reuse):
        parser.error("repeat must be positive and build-only cannot be combined with reuse")
    projects = {name: args.projects_dir.resolve() / name for name in PROBES}
    directory = (args.corpus_dir or (CORPUS if args.reuse else OUT / "corpus-current")).resolve()
    if args.build_only and args.out:
        parser.error("--build-only does not write a report")
    if not args.build_only:
        args.out = args.out or directory / ("replay.json" if args.reuse else "results.json")
        check_report(parser, args.out)
        report = args.out.resolve()
        if report == directory or report in directory.parents or any(
            path.parent == directory and (path == directory / "inputs.json" or path.suffix.lower() == ".wasm")
            for path in (report, *report.parents)
        ):
            parser.error("report conflicts with the corpus directory, inputs.json or a Wasm file")
    if args.reuse:
        try:
            inputs, hashes, provenance = checked_inputs(directory, projects, historical=True)
        except (ValueError, OSError) as error:
            parser.error(str(error))
    elif directory == CORPUS.resolve() or (directory.exists() and (
        not directory.is_dir() or any(directory.iterdir())
    )):
        parser.error("use a new or empty --corpus-dir for builds to preserve existing artifacts")

    if not args.build_only:
        fixtures = load_fixtures(parser, projects)
        release = ROOT / "_build" / "native" / "release" / "build" / "cmd" / "main"
        cli = shutil.which("main", path=str(release))
        previous = args.baseline_cli.resolve() if args.baseline_cli else None
        binaryen, wasm_tools = shutil.which("wasm-opt"), shutil.which("wasm-tools")
        if not (cli and binaryen and wasm_tools and all(shutil.which(n) for n in ("node", "moonrun"))):
            parser.error("native release CLI, Binaryen v133 (wasm-opt), wasm-tools, Node and moonrun are required")
        if previous and not previous.is_file():
            parser.error(f"baseline CLI missing: {previous}")
        if previous and sha256(previous) == sha256(Path(cli)):
            parser.error("baseline and current CLI must be distinct binaries")
        binaryen_version = run([binaryen, "--version"]).stdout.strip()
        require_v133(parser, binaryen_version)
        flags = binaryen_feature_flags(binaryen)

    if not args.reuse:
        if not shutil.which("moon") or not shutil.which("git"):
            parser.error("moon and git are required to build the corpus")
        for project in projects.values():
            if not project.is_dir():
                parser.error(f"missing build project under --projects-dir: {project}")
        directory.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="build-", dir=directory) as tmp:
            provenance = {name: build_project(project, Path(tmp), directory)
                          for name, project in projects.items()}
        (directory / "inputs.json").write_text(json.dumps(provenance, indent=2) + "\n", encoding="utf-8")
        try:
            inputs, hashes, provenance = checked_inputs(directory, projects, historical=False)
        except (ValueError, OSError) as error:
            parser.error(str(error))
        if args.build_only:
            return

    results, errors = [], []
    with tempfile.TemporaryDirectory(prefix="measure-") as tmp:
        for original, project in inputs:
            v8_validate(original)
            run([wasm_tools, "validate", str(original)])
            run([cli, "validate", str(original)])
            before = inspect(cli, original)
            for preset in PRESETS:
                for name, executable in (("MoonBit", cli), ("Binaryen", binaryen), ("Baseline", previous)):
                    if not executable:
                        continue
                    output = Path(tmp) / f"{original.stem}-{name}{preset}.wasm"
                    cmd = optimizer_command(executable, original, preset, output,
                                            binaryen_flags=flags if name == "Binaryen" else None)
                    row = {"fixture": original.name, "optimizer": name, "preset": preset,
                           "before_bytes": original.stat().st_size, "before_funcs": before["defined_func_count"]}
                    try:
                        times = measure(cmd, output, args.repeat)
                        row.update(sha256=sha256(output), after_bytes=output.stat().st_size,
                                   after_funcs=inspect(cli, output)["defined_func_count"],
                                   times_ms=times, median_ms=statistics.median(times))
                        row["saved_pct"] = 100 * (1 - row["after_bytes"] / row["before_bytes"])
                        run([wasm_tools, "validate", str(output)])
                        row["wasm_tools"] = True
                        v8_validate(output)
                        row["v8"] = True
                        run([cli, "validate", str(output)])
                        row["moonbit_validate"] = True
                        row["runtime"] = verify_runtime(
                            original, output, project, fixtures, require_identity=name != "Binaryen",
                        )
                        row["runtime_equivalent"] = not row["runtime"].endswith("export identity changed")
                        status = "OK" if row["runtime_equivalent"] else "IDENTITY MISMATCH"
                        print(f"[{status}] {original.name} {name} {preset} {row['after_bytes']:,} B "
                              f"{row['median_ms']:.1f} ms | {row['runtime']}")
                    except (RuntimeError, subprocess.TimeoutExpired) as error:
                        row["error"] = str(error)
                        errors.append(row)
                        print(f"[FAIL] {original.name} {name} {preset}: {error}")
                    results.append(row)

    write_report(args.out, {
        "cli_sha256": sha256(Path(cli)),
        "environment": {"platform": platform.platform(), "python": platform.python_version(),
                        "moon": run(["moon", "version"]).stdout.strip() if not args.reuse else None,
                        "binaryen": binaryen_version, "binaryen_flags": flags,
                        "wasm_tools": run([wasm_tools, "--version"]).stdout.strip(),
                        "node": run(["node", "--version"]).stdout.strip(),
                        "repeat": args.repeat, "warmups": 1, "timing": "CLI wall time"},
        "projects": provenance,
        "inputs": hashes,
        "runtime_fixture_sha256": {
            f"{project}/{CLI_FIXTURES[project][0]}/{name}": hashlib.sha256(data).hexdigest()
            for project, files in fixtures.items() for name, data in files.items()
        },
        "input_mode": "w10-reuse" if args.reuse else "fresh-build",
        "results": results,
    })
    validated = sum(
        all(row.get(validator, False) for validator in ("wasm_tools", "v8", "moonbit_validate"))
        for row in results
    )
    equivalent = sum(row.get("runtime_equivalent", False) for row in results)
    print(f"Corpus: {len(inputs)} inputs, {validated}/{len(results)} outputs passed all three "
          f"validators, {equivalent}/{len(results)} passed runtime equivalence; {args.out}")
    if errors:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
