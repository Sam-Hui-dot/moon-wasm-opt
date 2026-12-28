"""Assemble named Component Model binaries around the original MoonBit cores."""

import re
import shutil

from verify_oracle import FIXTURES, ROOT, run

HEADER = b"\0asm\x0d\0\x01\0"
PRESETS = ("-O1", "-O2", "-Oz")
LINEAR = """(component $linear
  (core module $kernel)
  (core module $adapter
    (import "kernel" "fib" (func $fib (param i32) (result i32)))
    (func (export "compute") (param i32) (result i32) local.get 0 call $fib))
  (core instance $k (instantiate $kernel))
  (core instance $a (instantiate $adapter (with "kernel" (instance $k))))
  (func (export "compute") (param "n" s32) (result s32)
    (canon lift (core func $a "compute"))))
"""
SELF_GC = """(component $self
  (core module $library)
  (core instance $lib (instantiate $library))
  (func (export "checksum") (param "seed" s32) (result s32)
    (canon lift (core func $lib "self_opt_checksum")))
  (component $child
    (core module $kernel)
    (core instance $k (instantiate $kernel))
    (func (export "fib") (param "n" s32) (result s32)
      (canon lift (core func $k "fib"))))
  (instance $inner (instantiate $child))
  (alias export $inner "fib" (func $fib))
  (export "fib" (func $fib)))
"""


def tools(parser):
    release = ROOT / "_build/native/release/build/cmd/main"
    cli = next((str(release / n) for n in ("main.exe", "main") if (release / n).is_file()), None)
    tool = shutil.which("wasm-tools")
    if cli is None or tool is None:
        parser.error("build the native release CLI and put wasm-tools on PATH")
    return cli, tool


def parse(tool, work, name, wat):
    source = work / (name + ".wat")
    source.write_text(wat, encoding="utf-8")
    output = work / (name + ".wasm")
    run([tool, "parse", source, "-o", output])
    return output


def uleb(size):
    return bytes([size]) if size < 128 else bytes([128 | (size & 127)]) + uleb(size >> 7)


def map_cores(data, transform):
    """Walk section envelopes in wire order and recalculate enclosing lengths."""
    if not data.startswith(HEADER):
        raise ValueError("expected component")
    out = bytearray(HEADER)
    pos = len(out)
    while pos < len(data):
        start = pos
        kind = data[pos]
        pos += 1
        size = 0
        for shift in range(0, 35, 7):
            byte = data[pos]
            pos += 1
            size |= (byte & 127) << shift
            if byte < 128:
                break
        else:
            raise ValueError("overflowing section size")
        end = pos + size
        if end > len(data):
            raise ValueError("truncated section")
        if kind in (1, 4):
            raw = data[pos:end]
            result = transform(raw) if kind == 1 else map_cores(raw, transform)
            out.append(kind)
            out.extend(uleb(len(result)))
            out.extend(result)
        else:
            out.extend(data[start:end])
        pos = end
    return bytes(out)


def assemble(tool, work, name, wat, inputs):
    # Assemble the wiring with wasm-tools. Substitute the original binaries
    # by ordinal so no print/parse cycle can normalize their code or metadata.
    shell = parse(tool, work, name + "-shell", wat)
    iterator = iter(inputs)

    def insert(original):
        path = next(iterator)
        return original if path is None else path.read_bytes()

    filled = work / (name + "-filled.wasm")
    filled.write_bytes(map_cores(shell.read_bytes(), insert))
    if list(iterator):
        raise ValueError("unused core input")
    result = work / (name + ".component.wasm")
    run([tool, "metadata", "add", "--processed-by", "moon-wasm-opt-fixtures=W22", filled, "-o", result])
    return result


def shim_exports(tool, cli, implemented=()):
    text = run([tool, "print", cli]).stdout
    types = dict(re.findall(r"^  \(type \(;(\d+);\) \(func(.*)\)\)$", text, re.M))
    imports = re.findall(r'^  \(import "([^"]+)" "([^"]+)" \(func .*?\(type (\d+)\)', text, re.M)
    if not imports or len(imports) != text.count('\n  (import '):
        raise ValueError(f"{cli.name}: expected flat function imports")
    value = {"i32": "i32.const 0", "i64": "i64.const 0", "f64": "f64.const 0",
             "externref": "ref.null extern"}
    exports = []
    for _, field, index in imports:
        if field in implemented:
            continue
        signature = types[index]
        body = " ".join(value[t] for t in re.findall(r"\(result (\w+)\)", signature))
        exports.append(f'(func (export "{field}"){signature} {body})')
    args = " ".join(f'(with "{name}" (instance $host))' for name in sorted({i[0] for i in imports}))
    return " ".join(exports), args


def cli_shell(tool, cli):
    # Structural shim only. The W25 command supplies real arguments and I/O.
    exports, args = shim_exports(tool, cli)
    return f"""(component $cli
      (core module $shim {exports})
      (core module $command)
      (core instance $host (instantiate $shim))
      (core instance $app (instantiate $command {args}))
      (func (export "run") (canon lift (core func $app "_start"))))"""


def real_components(tool, work):
    kernel = FIXTURES / "moonbit-kernel-wasm.wasm"
    kernel_gc = FIXTURES / "moonbit-kernel-wasmgc.wasm"
    library = FIXTURES / "moonbit-self-lib-wasmgc.wasm"
    cli = FIXTURES / "moonbit-self-cli-wasm.wasm"
    return {
        "linear": assemble(tool, work, "linear", LINEAR, [kernel, None]),
        "self-gc": assemble(tool, work, "self-gc", SELF_GC, [library, kernel_gc]),
        "wasi-cli": assemble(tool, work, "wasi-cli", cli_shell(tool, cli), [None, cli]),
    }


def stripped_size(tool, path, work):
    dest = work / "stripped.wasm"
    run([tool, "strip", "--all", path, "-o", dest])
    return dest.stat().st_size


# The variant flattens to tag + two s32s. The result is returned indirectly,
# with a one-byte discriminant and a payload aligned to four bytes.
ABI = """(component
  (import "adjust" (func $adjust (param "x" s32) (result s32)))
  (core func $lower (canon lower (func $adjust)))
  (core module $m
    (import "host" "adjust" (func $f (param i32) (result i32)))
    (memory (export "memory") 1)
    (global $calls (mut i32) (i32.const 0))
    (func (export "post") (param i32)
      global.get $calls i32.const 1 i32.add global.set $calls)
    (func (export "calls") (result i32) global.get $calls)
    (func (export "choose") (param i32 i32 i32) (result i32)
      i32.const 0 local.get 0 i32.store8
      i32.const 4 local.get 1 call $f i32.store
      i32.const 8 local.get 2 call $f i32.store
      i32.const 1 i32.const 1 i32.sub)
    (func (export "fail") unreachable)
    (func (result i32) i32.const 987))
  (core instance $i (instantiate $m (with "host" (instance (export "adjust" (func $lower))))))
  (alias core export $i "memory" (core memory $mem))
  (alias core export $i "post" (core func $post))
  (type $p (record (field "x" s32) (field "y" s32)))
  (type $q (variant (case "move" $p) (case "deny" s32)))
  (func $choose (param "q" $q) (result (result $p (error s32)))
    (canon lift (core func $i "choose") (memory $mem) (post-return $post)))
  (instance $api (export "point" (type $p)) (export "query" (type $q)) (export "choose" (func $choose)))
  (export "api" (instance $api))
  (func (export "calls") (result u32) (canon lift (core func $i "calls")))
  (func (export "fail") (canon lift (core func $i "fail"))))
"""
