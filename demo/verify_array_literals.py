"""Compare raw array literal bits before and after -Oz in V8."""

import shutil
import tempfile
from pathlib import Path

from verify_oracle import find_cli_cmd, run


def array_module(storage):
    packed = storage in ("i8", "i16")
    value = "i32" if packed else storage
    result = value.replace("f", "i")
    constants = [str(1234567 * i - 65537) for i in range(32)]
    if storage == "i64":
        constants[1:5] = ["0x123456789abcdef0", "-0x123456789abcdef0", "0x7fffffffffffffff", "-0x8000000000000000"]
    if value.startswith("f"):
        constants[:4] = ["-0", "0", "nan:0x412345", "-nan:0x612345"]
    writes = "\n".join(
        f"{'local.get 1' if i > 1 else ''} i32.const {i} {value}.const {constants[i]} array.set $a"
        for i in range(1, 32)
    )
    cast = f"{result}.reinterpret_{value}" if result != value else ""
    return f"""(module
      (type $a (array (mut {storage})))
      (func (export "read") (param i32) (result {result}) (local (ref $a))
        {value}.const {constants[0]} i32.const 32 array.new $a local.tee 1
        {writes}
        local.get 1 local.get 0 array.get{'_u' if packed else ''} $a {cast}))"""


COMPARE = """
const fs = require('node:fs');
const [before, after] = process.argv.slice(1).map(file =>
  new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(file))).exports.read);
for (let i = 0; i < 32; i++) {
  if (before(i) !== after(i)) throw Error('array mismatch at index ' + i);
}
"""


def main():
    cli = find_cli_cmd()
    tools = shutil.which("wasm-tools")
    if not tools:
        raise SystemExit("wasm-tools is required")
    with tempfile.TemporaryDirectory() as tmp:
        source, before, after = [str(Path(tmp) / file) for file in ("array.wat", "in.wasm", "out.wasm")]
        for storage in ("i8", "i16", "i32", "i64", "f32", "f64"):
            Path(source).write_text(array_module(storage), encoding="utf-8")
            run([tools, "parse", source, "-o", before])
            run([*cli, "opt", before, "-Oz", "--out", after])
            run([*cli, "validate", after])
            run([tools, "validate", after])
            if "array.new_data" not in run([tools, "print", after]).stdout:
                raise RuntimeError(f"{storage}: array literal was not converted")
            run(["node", "-e", COMPARE, "--", before, after])
            print(f"{storage}: 32/32 V8 reads matched")


if __name__ == "__main__":
    main()
