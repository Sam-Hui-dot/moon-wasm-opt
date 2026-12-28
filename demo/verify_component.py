"""Build component fixtures and compare MoonBit reports with wasm-tools."""

import argparse
import json
import re
import tempfile
import time
from pathlib import Path

import component_runtime as runtime
from component_fixtures import ABI, HEADER, PRESETS, parse, real_components, stripped_size, tools
from verify_oracle import (FIXTURES, OUT, run, verify_kernel_equivalence,
                           verify_self_gc_equivalence, verify_wasi_cases, verify_wasi_equivalence)


CORE_HEADER = b"\0asm\x01\0\0\0"
MODULE_ROW = re.compile(r"^\s+module\s+\|\s+(0x[\da-f]+)\s+-\s+(0x[\da-f]+)", re.M)
COMPONENT_ROW = re.compile(r"^\s+component\s+\|\s+(0x[\da-f]+)\s+-\s+(0x[\da-f]+)", re.M)
WIT_NAMES = re.compile(r'^\s{2}(import|export) ("(?:\\.|[^"])*"|[^ \n]+?):(?:\s|$)', re.M)
PRINT_NAMES = re.compile(r'^  \((import|export) (.*?)\s+\((?:core|func|instance|type|value|component)\b', re.M)
QUOTED = re.compile(r'"(?:\\.|[^"\\])*"')

MINIMAL = "(module (func (export \"answer\") (result i32) i32.const 42))"
MINIMAL_WIT = "package sprint:minimal; world minimal { export answer: func() -> u32; }"

INTERFACES_WIT = """package sprint:probe@1.0.0;
world interfaces {
  import inputs: interface {
    record point { x: s32, y: s32 }
    variant event { move(point), batch(list<point>), quit }
    notify: func(value: event);
  }
  import settings: interface { enabled: func() -> bool; }
  export answer: func() -> u32;
  export stats: interface { count: func() -> u32; }
}
"""

INTERFACES = """(module
  (import "inputs" "notify" (func (param i32 i32 i32)))
  (import "settings" "enabled" (func (result i32)))
  (memory (export "memory") 1)
  (func (export "answer") (result i32) i32.const 42)
  (func (export "stats#count") (result i32) i32.const 1))
"""

QUALIFIED_WIT = """package sprint:qualified@1.2.3;
interface clock { now: func() -> u32; }
world qualified { import clock; export answer: func() -> u32; }
"""

QUALIFIED = """(module
  (import "sprint:qualified/clock@1.2.3" "now" (func (result i32)))
  (func (export "answer") (result i32) call 0))
"""

NESTED = """(component
  (core type $signature (func (result i32)))
  (core type (module
    (alias outer 1 $signature (type $f))
    (export "read" (func (type $f)))))
  (core module $shared (func (export "read") (result i32) i32.const 7))
  (component $child
    (alias outer 1 $shared (core module $shared))
    (core module (type $node (struct (field i32)))
      (func (result (ref $node)) i32.const 3 struct.new $node))
    (core instance $lib (instantiate $shared))
    (alias core export $lib "read" (core func $read))
    (type $read-type (func (result u32)))
    (func $read (type $read-type) (canon lift (core func $read)))
    (export "read" (func $read)))
  (instance $child (instantiate $child))
  (alias export $child "read" (func $read))
  (export "read" (func $read)))
"""


REDUNDANT = """(module
  (func (param i32) (result i32) local.get 0 i32.const 0 i32.add)
  (func (export "compute") (param i32) (result i32)
    local.get 0 call 0 i32.const 6 i32.const 7 i32.mul i32.add)
  (func (result i32) i32.const 99))
"""
REDUNDANT_WIT = "package sprint:arithmetic; world arithmetic { export compute: func(x: s32) -> s32; }"

GC_NESTED = """(component
  (component $inner
    (core module $m
      (type $pair (struct (field i32) (field i32)))
      (func (param (ref $pair)) (result i32)
        local.get 0 struct.get $pair 0 local.get 0 struct.get $pair 1 i32.add)
      (func (export "compute") (param i32) (result i32)
        local.get 0 i32.const 6 i32.const 7 i32.mul struct.new $pair call 0
        i32.const 0 i32.add)
      (func (result i32) i32.const 97))
    (core instance $i (instantiate $m))
    (func (export "compute") (param "x" s32) (result s32)
      (canon lift (core func $i "compute"))))
  (instance $i (instantiate $inner))
  (alias export $i "compute" (func $compute))
  (export "compute" (func $compute)))
"""

PROBE = """
const fs = require('fs');
const samples = [-2147483648, -73, 0, 1, 42, 2147483647];
const calls = [], instances = [];
let shim;
for (const file of process.argv.slice(1)) {
  const mod = new WebAssembly.Module(fs.readFileSync(file));
  const imports = Object.create(null);
  const descriptors = WebAssembly.Module.imports(mod);
  for (const {module, name, kind} of descriptors) {
    const group = imports[module] ??= Object.create(null);
    if (kind === 'function') group[name] = (...args) => { calls.push([module,name,args]); return 17; };
    else if (kind === 'table' && shim) group[name] = shim;
    else throw Error('unexpected import');
  }
  const api = new WebAssembly.Instance(mod, imports).exports;
  if (api.$imports) shim = api.$imports;
  instances.push([descriptors, api]);
}
// The fixup module initializes the shim table during instantiation.
const values = instances.map(([imports, api]) => [imports, Object.entries(api).map(([name, item]) => [
  name, typeof item === 'function' ? samples.map(x => item(x)) :
        item instanceof WebAssembly.Table ? item.length : item.buffer.byteLength
])]);
console.log(JSON.stringify([values, calls]));
"""


def verify_real(name, probes, label):
    (first, second), (new_first, new_second) = [[Path(p) for p in side] for side in probes]

    def original(path, filename):
        require(path.read_bytes() == (FIXTURES / filename).read_bytes(), f"{label}: changed {filename}")

    if name == "linear":
        original(first, "moonbit-kernel-wasm.wasm")
        verify_kernel_equivalence(first, new_first, label)
        linked = """
const fs = require('fs');
function load(file, imports) {
  return new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(file)), imports).exports;
}
const kernel = load(process.argv[1], {});
const {compute} = load(process.argv[2], {kernel});
console.log(JSON.stringify([0, 1, 10, 25].map(n => compute(n))));
"""
        for files in probes:
            require(json.loads(run(["node", "-e", linked, *files]).stdout) == [0, 1, 55, 75025],
                    f"{label}: linked adapter results differ")
    elif name == "self-gc":
        original(first, "moonbit-self-lib-wasmgc.wasm")
        original(second, "moonbit-kernel-wasmgc.wasm")
        verify_self_gc_equivalence(first, new_first, label)
        verify_kernel_equivalence(second, new_second, label)
    elif name == "wasi-cli":
        original(second, "moonbit-self-cli-wasm.wasm")
        host = Path(__file__).resolve().with_name("component_cli.cjs")
        shims = {second: first, new_second: new_first}

        def node_runner(command):
            return ["node", "--no-warnings", host, shims[command], command]

        verify_wasi_cases(second, new_second, "Node WASI + MoonBit shim", node_runner)
        require(verify_wasi_equivalence(second, new_second).startswith("5/5"), f"{label}: CLI cases skipped")
    else:
        raise ValueError(f"no runtime probe for {name}")


def wiring(node):
    return (node["imports"], node["exports"],
            [{k: v for k, v in edge.items() if k != "offset"} for edge in node["dependencies"]])


def verify_optimization(cli, tool, path, work, before, nodes, real):
    reference = run([tool, "component", "wit", str(path)]).stdout
    require_shrink = path.stem in ("arithmetic", "gc-nested")
    results = {}
    if real:
        names = {s.get("name") for s in nodes[0]["sections"]}
        require({"component-name", "producers"} <= names, f"{real}: missing metadata")
        original_stripped = stripped_size(tool, path, work)
    for preset in PRESETS:
        dest = work / f"{path.stem}{preset}.wasm"
        label = dest.name
        report = json.loads(run([cli, "opt-component", str(path), preset, "--out", str(dest),
                                 "--report-format", "json"]).stdout)
        run([tool, "validate", "--features", "all", str(dest)])
        require(run([tool, "component", "wit", str(dest)]).stdout == reference, f"{label}: WIT changed")
        after = dest.read_bytes()
        require(report["before_bytes"] == len(before) and report["after_bytes"] == len(after)
                and report["saved_bytes"] == len(before) - len(after) >= 0, f"{label}: size mismatch")
        if require_shrink:
            require(len(after) < len(before), f"{label}: expected real savings")
        new_nodes = list(tree(json.loads(run([cli, "component", "inspect", str(dest),
                                              "--format", "json"]).stdout)))
        bounds = ranges(MODULE_ROW, run([tool, "objdump", str(dest)]).stdout)
        modules = [item for node in tree(report) for item in node["core_modules"]]
        skipped = sum(bool(item.get("skip_reason")) for item in modules)
        require(report["core_module_count"] == len(modules) and report["skipped_count"] == skipped
                and report["optimized_count"] == len(modules) - skipped
                and report["child_component_count"] == len(nodes) - 1, f"{label}: incorrect tree counts")
        gc = sum(m["is_wasmgc"] for m in modules)
        require((report["linear_count"], report["wasmgc_count"]) == (len(modules) - gc, gc)
                and report["core_before_bytes"] == nodes[0]["core_bytes"]
                and report["core_after_bytes"] == new_nodes[0]["core_bytes"], f"{label}: incorrect totals")
        if preset == "-O1":
            require(all("component-name" not in (m.get("skip_reason") or "") for m in modules),
                    f"{label}: component names blocked optimization")
            if real:
                require(all(m.get("skip_reason") in (None, "no size reduction") for m in modules),
                        f"{label}: unexpected preservation-mode skip")
        measured = []
        probes = [[], []]
        for old, new, stats in zip(nodes, new_nodes, tree(report), strict=True):
            require(stats["offset"] == old["offset"] and stats["after_bytes"] == new["total_bytes"],
                    f"{label}: invalid component offset/length")
            require(wiring(old) == wiring(new), f"{label}: component wiring changed")
            retained = [s for s in old["sections"] if preset == "-O1" or
                        s.get("name") not in ("component-name", "producers")]
            for a, b in zip(retained, new["sections"], strict=True):
                require(a["id"] == b["id"], f"{label}: section order changed")
                if a["id"] not in (1, 4) or a["payload_bytes"] == b["payload_bytes"]:
                    require(before[a["offset"]:a["payload_offset"] + a["payload_bytes"]] ==
                            after[b["offset"]:b["payload_offset"] + b["payload_bytes"]],
                            f"{label}: section {a['kind']} changed")
            for a, b, item in zip(old["core_modules"], new["core_modules"], stats["core_modules"], strict=True):
                require((item["offset"], item["before_bytes"], item["after_bytes"]) ==
                        (a["offset"], a["bytes"], b["bytes"]) and b["bytes"] <= a["bytes"]
                        and item["saved_bytes"] == a["bytes"] - b["bytes"]
                        and item["index"] == a["index"] == b["index"]
                        and item["is_wasmgc"] == a["report"]["is_wasmgc"]
                        and bool(item.get("skip_reason")) == (a["bytes"] == b["bytes"]),
                        f"{label}: incorrect module report")
                measured.append((b["offset"], b["bytes"]))
                for side, (data, info) in enumerate(((before, a), (after, b))):
                    core = work / f"probe-{len(measured)}-{side}.wasm"
                    core.write_bytes(data[info["offset"]:info["offset"] + info["bytes"]])
                    probes[side].append(str(core))
                    if require_shrink:
                        stripped = work / "stripped.wasm"
                        run([tool, "strip", "--all", str(core), "-o", str(stripped)])
                        if side == 0:
                            original_size = stripped.stat().st_size
                        else:
                            require(stripped.stat().st_size < original_size, f"{label}: metadata-only savings")
        if real:
            stripped = stripped_size(tool, dest, work)
            require(stripped < original_stripped, f"{label}: metadata-only savings")
            require(report["wasmgc_count"] == (2 if real == "self-gc" else 0),
                    f"{label}: incorrect core classification")
            app_indices = {"linear": (0,), "self-gc": (0, 1), "wasi-cli": (1,)}
            for i in app_indices[real]:
                require(stripped_size(tool, probes[1][i], work) < stripped_size(tool, probes[0][i], work),
                        f"{label}: application core {i} failed to shrink")
            report.update(stripped_before=original_stripped, stripped_after=stripped)
            verify_real(real, probes, label)
        elif path.stem not in (*runtime.PINS, "abi"):
            observed = [run(["node", "-e", PROBE, *files]).stdout for files in probes]
            require(observed[0] == observed[1], f"{label}: core behavior changed")
        if require_shrink:
            expected = [-2147483606, -31, 42, 43, 84, -2147483607]
            require(json.loads(observed[0])[0] == [[[], [["compute", expected]]]],
                    f"{label}: incorrect compute results")
        require(sorted(measured) == bounds, f"{label}: output core offsets differ")
        report["sha256"] = runtime.digest(dest)
        results[preset] = report
        print(f"[OPT OK] {label}: {len(before)} -> {len(after)} B")
    return results


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def wrap(tool, work, name, wat, wit):
    core = parse(tool, work, name + "-core", wat)
    interface = work / (name + ".wit")
    interface.write_text(wit, encoding="utf-8")
    tagged = work / (name + "-embedded.wasm")
    result = work / (name + ".wasm")
    run([tool, "component", "embed", "--world", name, str(interface), str(core), "-o", str(tagged)])
    run([tool, "component", "new", str(tagged), "-o", str(result)])
    return result


def ranges(matches, source):
    return [(int(a, 16), int(b, 16) - int(a, 16)) for a, b in matches.findall(source)]


def tree(report):
    yield report
    for child in report["children"]:
        yield from tree(child)


def names_in_wit_summary(text):
    names = {"import": [], "export": []}
    for side, name in WIT_NAMES.findall(text):
        names[side].append(json.loads(name) if name.startswith('"') else name.lstrip("%"))
    return names


def names_in_print(text):
    names = {"import": [], "export": []}
    for side, line in PRINT_NAMES.findall(text):
        # The printer can emit index/name annotations before the external name.
        names[side].append(json.loads(QUOTED.findall(line)[-1]))
    return names


def wit_declarations(document, world, side):
    entries = {}
    for name, entry in world[side + "s"].items():
        interface = entry.get("interface")
        if interface is not None and name == f"interface-{interface['id']}":
            definition = document["interfaces"][interface["id"]]
            if definition["name"] is not None:
                package = document["packages"][definition["package"]]["name"]
                prefix, at, version = package.partition("@")
                name = f"{prefix}/{definition['name']}{at}{version}"
        entries[name] = entry
    return entries


def verify_component(cli, tool, path, work, real=None):
    file = str(path)
    source = path.read_bytes()
    run([tool, "validate", "--features", "all", file])
    run([cli, "component", "validate", file, "--format", "json"])
    report = json.loads(run([cli, "component", "inspect", file, "--format", "json"]).stdout)
    wit = run([cli, "component", "wit", file]).stdout
    reference_wit = json.loads(run([tool, "component", "wit", "--json", file]).stdout)
    reference_print = run([tool, "print", file]).stdout
    reference_dump = run([tool, "objdump", file]).stdout
    world = reference_wit["worlds"][0]
    print_names = names_in_print(reference_print)
    wit_names = names_in_wit_summary(wit)
    require(report["total_bytes"] == len(source), f"{path.name}: incorrect component size")
    # wasm-tools merges the members of a single named WIT interface
    # imported and exported by the world (lists only exports list-param-large).
    by_interface = {}
    for side in ("import", "export"):
        entries = report[side + "s"]
        actual = sorted(entry["name"] for entry in entries)
        declarations = wit_declarations(reference_wit, world, side)
        expected = sorted(declarations)
        require(actual == expected == sorted(print_names[side]) == sorted(wit_names[side]),
                f"{path.name}: {side} names differ: {actual}, {expected}, {print_names[side]}, {wit_names[side]}")
        for entry in entries:
            interface = declarations[entry["name"]].get("interface")
            if interface is not None:
                members = [m["name"] for m in entry["members"]]
                require(len(members) == len(set(members)), f"{path.name}: duplicate interface member")
                by_interface.setdefault(interface["id"], set()).update(members)
    for index, actual in by_interface.items():
        definition = reference_wit["interfaces"][index]
        expected = set(definition["types"]) | set(definition["functions"])
        require(actual == expected, f"{path.name}: interface {index} differs: {actual ^ expected}")

    nodes = list(tree(report))
    require(sorted((c["offset"], c["total_bytes"]) for c in nodes[1:]) ==
            sorted(ranges(COMPONENT_ROW, reference_dump)), f"{path.name}: nested component bounds differ")
    cores = sorted((m for c in nodes for m in c["core_modules"]), key=lambda m: m["offset"])
    require([(m["offset"], m["bytes"]) for m in cores] == ranges(MODULE_ROW, reference_dump),
            f"{path.name}: embedded module offsets or sizes differ")
    require(len(cores) == len(re.findall(r"^\s+\(core module ", reference_print, re.M)), f"{path.name}: core module count differs")
    require(report["core_module_count"] == report["valid_core_modules"] == len(cores),
            f"{path.name}: core validation count differs")
    require(report["core_bytes"] == sum(m["bytes"] for m in cores), f"{path.name}: core byte sum differs")

    for i, core in enumerate(cores):
        start, length = core["offset"], core["bytes"]
        core_path = work / f"{path.stem}-extracted-{i}.wasm"
        core_path.write_bytes(source[start:start + length])
        require(source[start:start + 8] == CORE_HEADER, f"{path.name}: embedded core header disagrees")
        run([tool, "validate", str(core_path)])
        reference = run([tool, "objdump", str(core_path)]).stdout
        funcs = re.search(r"^\s+functions\s+\|.*\|\s+(\d+) count$", reference, re.M)
        require(core["valid"] and core["report"]["total_bytes"] == length and
                core["report"]["defined_func_count"] == (int(funcs[1]) if funcs else 0),
                f"{path.name}: embedded core validation or function count differs")
    result = {
        "optimization": verify_optimization(cli, tool, path, work, source, nodes, real),
        "fixture": path.stem,
        "bytes": len(source),
        "core_modules": [{"offset": m["offset"], "bytes": m["bytes"],
                          "functions": m["report"]["defined_func_count"],
                          "wasmgc": m["report"]["is_wasmgc"]} for m in cores],
        "core_bytes": report["core_bytes"],
        "valid_core_modules": report["valid_core_modules"],
        "nested_components": report["child_component_count"],
        "sections": sorted({s["kind"] for c in nodes for s in c["sections"]}),
        "names": wit_names,
    }
    if path.stem == "interfaces":
        require(all(t in wit for t in ("record point", "variant event", "list<point>", "value: event")),
                "interfaces: WIT summary lost named record, variant or list types")
    print(f"[COMPONENT OK] {path.stem}: {len(source)} B, {len(cores)} cores / {result['core_bytes']} B, {wit_names}")
    return result


def verify_negative(cli, tool, path):
    oracle = run([tool, "validate", str(path)], check=False)
    result = run([cli, "component", "validate", str(path), "--format", "json"], check=False)
    dest = path.with_suffix(".out.wasm")
    rejected = run([cli, "opt-component", str(path), "--out", str(dest)], check=False)
    require(rejected.returncode == 2 and not dest.exists(), f"{path.name}: optimizer accepted invalid input")
    detail = json.loads(result.stdout)
    require(oracle.returncode != 0 and result.returncode == 1 and detail["ok"] is False
            and isinstance(detail["offset"], int) and detail["section"] and detail["error"],
            f"{path.name}: expected an oracle rejection and a structured MoonBit diagnostic")
    print(f"[REJECTED] {path.stem}: byte {detail['offset']}, {detail['section']}, {detail['error']}")
    return {"fixture": path.stem, **detail}


def controls(tool, work):
    minimal = wrap(tool, work, "minimal", MINIMAL, MINIMAL_WIT)
    interfaces = wrap(tool, work, "interfaces", INTERFACES, INTERFACES_WIT)
    nested = parse(tool, work, "nested", NESTED)
    qualified = wrap(tool, work, "qualified", QUALIFIED, QUALIFIED_WIT)
    arithmetic = wrap(tool, work, "arithmetic", REDUNDANT, REDUNDANT_WIT)
    gc_nested = parse(tool, work, "gc-nested", GC_NESTED)
    # Exclude metadata savings and exercise O1 on the original metadata-free controls.
    for fixture in (arithmetic, gc_nested):
        stripped = fixture.with_suffix(".stripped.wasm")
        run([tool, "strip", "--all", str(fixture), "-o", str(stripped)])
        stripped.replace(fixture)
    paths = {p.stem: p for p in (minimal, interfaces, nested, qualified, arithmetic, gc_nested)}
    paths["abi"] = parse(tool, work, "abi", ABI)
    return paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT / "component-results.json")
    args = parser.parse_args()
    cli, tool = tools(parser)
    environment = runtime.install()
    start = time.perf_counter()
    with tempfile.TemporaryDirectory(dir=OUT, prefix="moon-component-") as tmp:
        work = Path(tmp)
        paths = controls(tool, work)
        interfaces = paths["interfaces"]
        real = real_components(tool, work)
        paths.update(real)
        paths.update(runtime.upstream())
        positive = [verify_component(cli, tool, path, work, name if name in real else None)
                    for name, path in paths.items()]
        batches = {n: {"original": p, **{k: work / f"{p.stem}{k}.wasm" for k in PRESETS}}
                   for n, p in paths.items()}
        executed = runtime.execute(work, batches)
        print(f"[JCO OK] {len(executed)} components x 4 executions")
        invalid = parse(tool, work, "invalid-core", "(component (core module (func (result i32))))")
        negatives = [invalid]
        for name, binary in {
            "truncated-header": HEADER[:6],
            "truncated-payload": interfaces.read_bytes()[:-1],
            "oversized-section": HEADER + b"\x07\xff\xff\xff\xff\x0f",
            "invalid-section-id": HEADER + b"\x0d\0",
            "invalid-utf8-name": HEADER + b"\0\x02\x01\xff",
            "trailing-type-entry": HEADER + b"\x07\x03\x01\x79\0",
            "invalid-function-type": HEADER + b"\x07\x02\x01\x79\x0a\x06\x01\x00\x01x\x01\x00",
            "invalid-index": HEADER + b"\x0a\x06\x01\x00\x01x\x01\x00",
            "nested-truncated-header": HEADER + b"\x04\x04\0asm",
        }.items():
            path = work / (name + ".wasm")
            path.write_bytes(binary)
            negatives.append(path)
        rejected = [verify_negative(cli, tool, path) for path in negatives]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps({"wasm_tools": run([tool, "--version"]).stdout.strip(),
                                    "environment": environment, "runtime": executed,
                                    "cli_sha256": runtime.digest(Path(cli)), "valid": positive, "rejected": rejected}, indent=2) +
                        "\n", encoding="utf-8")
    print(f"Component oracle: {len(positive)} accepted, {len(rejected)} rejected. Elapsed: {time.perf_counter() - start:.2f}s. Results: {args.out}")


if __name__ == "__main__":
    main()
