"""Measure sections and private type/function counts on -Oz WasmGC outputs.

The WAT scan uses numeric type/function indices as printed on the stripped corpus
outputs. Structural duplicate counts omit the rec-group boundary but keep
composite structure and field mutability. Counts describe candidates, since
nominal subtyping and dynamic uses can prevent a merge.
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
import subprocess
import shutil
import tempfile

from verify_oracle import FIXTURES, OUT, binaryen_feature_flags, find_cli_cmd, run
heap_ref = r"\(ref(?: null)? (\d+)\)"
type_use = r"\(type (\d+)\)"
gc_op = r"\b(?:struct\.(?:new(?:_default)?|get(?:_[su])?|set)|array\.(?:new(?:_default|_fixed|_elem|_data)?|get(?:_[su])?|set|fill|init_(?:elem|data)|copy)|ref\.null) (\d+)"
exports = re.compile(r'  \(export "[^"]*" \((func|global|table|tag) (\d+)\)\)')
headers = re.compile(r'^  \((func|global|table|tag) \(;(\d+);\)|^  \(import .* \((func|global|table|tag) \(;(\d+);\)')
abstract = re.compile(r"\b(?:anyref|eqref|structref|arrayref|funcref|externref|ref (?:null )?(?:any|eq|struct|array|func|extern))\b")
concrete_type = re.compile(r"\s+\(type \(;(\d+);\) (.*)\)")
dispatch = re.compile(r"\b(?:ref\.(?:test|cast)|br_on_cast(?:_fail)?)\b")
array_copy = re.compile(r"\barray\.copy \d+ (\d+)")
typed_call = re.compile(r"\b(?:return_)?call_ref (\d+)")
direct_call = re.compile(r"\b(?:return_)?call (\d+)\b")
func_ref = re.compile(r"\bref\.func (\d+)\b")

def uses(line):
    return {int(n) for pat in (heap_ref, type_use, gc_op, array_copy, typed_call)
            for n in re.findall(pat, line)}

def close(seed, graph):
    result = set(seed)
    todo = list(result)
    while todo:
        for target in graph[todo.pop()]:
            if target not in result:
                result.add(target)
                todo.append(target)
    return result

def read_leb(raw, pos):
    value, shift = 0, 0
    while True:
        byte = raw[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, pos
        shift += 7


def sections(raw):
    result = {}
    pos = 8
    while pos < len(raw):
        start, tag = pos, raw[pos]
        size, payload = read_leb(raw, pos + 1)
        pos = payload + size
        if tag:
            result[tag] = (pos - start, raw[payload:pos])
    return result


def type_encoding(payload):
    """Read explicit rec/sub headers directly, including redundant encodings."""
    group_count, pos = read_leb(payload, 0)
    heads = Counter()
    kinds = Counter()

    def field(pos):
        code = payload[pos]
        pos += 1
        if code in (0x63, 0x64):
            _, pos = read_leb(payload, pos)  # Same width for a signed heap type.
        return pos

    for _ in range(group_count):
        count = 1
        if payload[pos] == 0x4E:
            heads["rec"] += 1
            count, pos = read_leb(payload, pos + 1)
        for _ in range(count):
            head = payload[pos]
            if head in (0x4F, 0x50):
                count_supers, pos = read_leb(payload, pos + 1)
                heads["sub final" if head == 0x4F else "sub"] += 1
                for _ in range(count_supers):
                    _, pos = read_leb(payload, pos)
            tag = payload[pos]
            pos += 1
            if tag == 0x60:
                kinds["func"] += 1
                for _ in range(2):
                    length, pos = read_leb(payload, pos)
                    for _ in range(length):
                        pos = field(pos)
            elif tag == 0x5F:
                kinds["struct"] += 1
                length, pos = read_leb(payload, pos)
                for _ in range(length):
                    pos = field(pos) + 1  # Mutability byte.
            elif tag == 0x5E:
                kinds["array"] += 1
                pos = field(pos) + 1
            else:
                raise ValueError(f"Unknown type tag {tag:#04x}")
    if pos != len(payload):
        raise ValueError("Trailing data in type section")
    return dict(heads), dict(kinds)


def analyze(printer, path):
    wat = subprocess.check_output([printer, "print", "--color", "never", path], encoding="utf-8")
    binary_sections = sections(path.read_bytes())
    heads, kinds = type_encoding(binary_sections[1][1])
    group = None
    groups, types, metadata, function_bodies = [], [], {}, {}
    live_roots, imports, boundary, dynamic, refs = set(), set(), set(), set(), set()
    called = Counter()
    current = None
    for line in wat.splitlines():
        if line == "  (rec":
            group = []
            groups.append(group)
            continue
        if group is not None and line == "  )":
            group = None
            continue
        if match := concrete_type.fullmatch(line):
            idx, shape = int(match[1]), match[2]
            assert idx == len(types), (idx, len(types))
            if group is None:
                groups.append([idx])
            else:
                group.append(idx)
            sub = re.match(r"\(sub (final )?((?:\d+ )*)", shape)
            supers = {int(n) for n in sub[2].split()} if sub else set()
            body = shape[sub.end():-1] if sub else shape
            types.append((shape, body, (("final" if sub[1] else "open") if sub else "bare"), supers, uses(body) | supers))
            continue
        if match := headers.match(line):
            kind, idx = (match[1], match[2]) if match[1] else (match[3], match[4])
            key = kind, int(idx)
            metadata[key] = line
            if match[3]:
                imports.add(key)
            elif kind == "func":
                current = []
                function_bodies[int(idx)] = current
        if line.startswith("  )"):
            current = None
        elif current is not None and line.startswith("    "):
            current.append(line)
        if match := exports.match(line):
            boundary.add((match[1], int(match[2])))
        if m := re.match(r"  \(start (\d+)\)", line):
            boundary.add(("func", int(m[1])))
        if "(elem " in line and " declare " not in line:
            for n in re.findall(r"\bfunc ((?:\d+\s*)+)", line):
                refs.update(map(int, n.split()))
        live_roots.update(uses(line))
        if dispatch.search(line) or "call_indirect" in line:
            dynamic.update(uses(line))
        refs.update(map(int, func_ref.findall(line)))
        called.update(map(int, direct_call.findall(line)))
    graph = [t[4] for t in types]
    own_group = {t: g for g, items in enumerate(groups) for t in items}
    interface = set()
    abstract_boundary = False
    for key in imports | boundary:
        line = metadata[key]
        interface.update(uses(line))
        abstract_boundary |= bool(abstract.search(line))
    effective_graph = [edges | set(groups[own_group[t]]) for t, edges in enumerate(graph)]
    escaped = close(interface, effective_graph)
    if abstract_boundary:
        escaped = set(range(len(types)))
    visible = close(dynamic, effective_graph)
    structural = defaultdict(list)
    for idx, (shape, body, _, supers, _) in enumerate(types):
        if idx not in escaped:
            key = re.sub(heap_ref, lambda m: m[0].replace(m[1], "$self") if int(m[1]) == idx else m[0], body)
            structural[key].append(idx)
    duplicates = Counter()
    for key, items in structural.items():
        if len(items) > 1:
            duplicates[key[1:].split()[0].rstrip(")")] += len(items) - 1
    live = close(live_roots, graph)
    used_as_super = set().union(*(t[3] for t in types))
    small = [f for f, body in function_bodies.items() if ("func", f) not in boundary
             and f not in refs and called[f] == 1 and len(body) <= 12]
    return {
        "bytes": path.stat().st_size, "sections": {k: v[0] for k, v in binary_sections.items()},
        "type_groups": len(groups), "explicit_rec": heads.get("rec", 0),
        "max_rec": max(map(len, groups)), "types": len(types), "type_kinds": kinds, "boundary_types": len(escaped),
        "canonical_cast_dependency_types": len(visible), "dynamic_targets": len(dynamic),
        "private_dead_outside_groups": len(set(range(len(types))) - live - escaped),
        "explicit_sub": heads.get("sub", 0), "explicit_final": heads.get("sub final", 0),
        "standalone_open_private": sum(t[2] == "open" and not t[3] and i not in (escaped | used_as_super)
                                       for i,t in enumerate(types)),
        "structural_duplicates": dict(duplicates), "defined": len(function_bodies),
        "small_single_private": len(small),
        "private_single": sum(called[f] == 1 and f not in refs and ("func", f) not in boundary
                              for f in function_bodies),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--w7-cli", type=Path, required=True)
    parser.add_argument("--out", type=Path, default=OUT / "w8-sections.json")
    args = parser.parse_args()
    cli = find_cli_cmd()
    printer = shutil.which("wasm-tools")
    binaryen = shutil.which("wasm-opt")
    if len(cli) != 1 or not args.w7_cli.is_file() or not printer or not binaryen:
        parser.error("provide the W7 CLI and build the current native release CLI; put both tools on PATH")
    version = run([binaryen, "--version"]).stdout.strip()
    if version.split(" (")[0] != "wasm-opt version 133":
        parser.error(f"expected Binaryen v133, found {version}")
    flags = binaryen_feature_flags(binaryen)
    inputs = (
        FIXTURES / "moonbit-self-lib-wasmgc.wasm",
        OUT / "corpus" / "moon-tla-wasm-gc.wasm",
        OUT / "corpus" / "moon-pprof-wasm-gc.wasm",
    )
    result = {}
    with tempfile.TemporaryDirectory(prefix="w8-sections-") as tmp:
        optimized = Path(tmp) / "result.wasm"
        report = Path(tmp) / "passes.json"
        for src in inputs:
            if not src.is_file():
                parser.error(f"missing pinned corpus input: {src}")
            rows = {}
            for tag, executable in (("W7", args.w7_cli.resolve()), ("W8", cli[0])):
                run([str(executable), "opt", str(src), "-Oz", "--out", str(optimized),
                     "--report-format", "json", "--report-out", str(report)])
                rows[tag] = analyze(printer, optimized)
                rows[tag]["passes"] = json.loads(report.read_text(encoding="utf-8"))["passes"]
            run([binaryen, "-Oz", *flags, str(src), "-o", str(optimized)])
            rows["v133"] = analyze(printer, optimized)
            result[src.name] = rows
            print(src.name, *(f"{tag} {row['bytes']:,} B" for tag, row in rows.items()), sep=" | ")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
