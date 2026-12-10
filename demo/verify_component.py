"""Build component fixtures and compare MoonBit reports with wasm-tools."""

import argparse
import json
import re
import shutil
import tempfile
from pathlib import Path

from verify_oracle import OUT, ROOT, run


HEADER = b"\0asm\x0d\0\x01\0"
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


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def parse(tool, work, name, wat):
    source = work / (name + ".wat")
    source.write_text(wat, encoding="utf-8")
    output = work / (name + ".wasm")
    run([tool, "parse", str(source), "-o", str(output)])
    return output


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


def verify_component(cli, tool, path, work):
    file = str(path)
    source = path.read_bytes()
    run([tool, "validate", file])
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
                definition = reference_wit["interfaces"][interface["id"]]
                members = sorted(set(definition["types"]) | set(definition["functions"]))
                actual_members = sorted(member["name"] for member in entry["members"])
                require(actual_members == members, f"{path.name}: interface {entry['name']} members differ")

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
    detail = json.loads(result.stdout)
    require(oracle.returncode != 0 and result.returncode == 1 and detail["ok"] is False
            and isinstance(detail["offset"], int) and detail["section"] and detail["error"],
            f"{path.name}: expected an oracle rejection and a structured MoonBit diagnostic")
    print(f"[REJECTED] {path.stem}: byte {detail['offset']}, {detail['section']}, {detail['error']}")
    return {"fixture": path.stem, **detail}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT / "component-results.json")
    args = parser.parse_args()
    release = ROOT / "_build" / "native" / "release" / "build" / "cmd" / "main"
    cli = next((str(release / n) for n in ("main.exe", "main") if (release / n).is_file()), None)
    tool = shutil.which("wasm-tools")
    if cli is None or tool is None:
        parser.error("build the native release CLI and put wasm-tools on PATH")
    with tempfile.TemporaryDirectory(prefix="moon-component-") as tmp:
        work = Path(tmp)
        minimal = wrap(tool, work, "minimal", MINIMAL, MINIMAL_WIT)
        interfaces = wrap(tool, work, "interfaces", INTERFACES, INTERFACES_WIT)
        nested = parse(tool, work, "nested", NESTED)
        qualified = wrap(tool, work, "qualified", QUALIFIED, QUALIFIED_WIT)
        positive = [verify_component(cli, tool, path, work)
                    for path in (minimal, interfaces, nested, qualified)]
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
                                    "valid": positive, "rejected": rejected}, indent=2) +
                        "\n", encoding="utf-8")
    print(f"Component oracle: {len(positive)} accepted, {len(rejected)} rejected. Results: {args.out}")


if __name__ == "__main__":
    main()
