"""Validate round-tripped and optimized spec modules and compare V8 execution."""
import argparse
import json
import re
import shutil
import tempfile
from pathlib import Path

from verify_oracle import regression_tools, find_cli_cmd, run
from verify_validate import verify as verify_static

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "demo" / "out"
OUT.mkdir(parents=True, exist_ok=True)

BASELINE_CORE_SUITES = {
    "i32.wast", "i64.wast", "f32.wast", "f64.wast", "f32_cmp.wast", "f64_cmp.wast",
    "conversions.wast", "block.wast", "loop.wast", "if.wast", "br.wast", "br_if.wast",
    "br_table.wast", "call.wast", "call_indirect.wast", "return.wast", "return_call.wast",
    "local_get.wast", "local_set.wast", "local_tee.wast", "global.wast", "select.wast",
    "nop.wast", "unreachable.wast", "forward.wast", "fac.wast", "switch.wast",
    "memory.wast", "memory_grow.wast", "memory_copy.wast", "memory_fill.wast",
    "memory_init.wast", "data.wast", "elem.wast", "table_get.wast", "table_set.wast",
    "ref_func.wast", "ref_null.wast", "ref_is_null.wast", "simd_const.wast",
    "simd_i32x4_arith.wast", "align.wast", "annotations.wast", "comments.wast",
    "utf8-invalid-encoding.wast",
}

BASELINE_GC_SUITES = {
    "struct.wast", "array.wast", "array_new_data.wast", "array_copy.wast",
    "ref_cast.wast", "ref_test.wast", "br_on_cast.wast", "br_on_cast_fail.wast",
    "br_on_non_null.wast", "br_on_null.wast", "i31.wast", "rec.wast",
    "type-subtyping.wast", "type-equivalence.wast", "call_ref.wast",
    "return_call_ref.wast", "ref_eq.wast", "ref_as_non_null.wast",
}

# The pinned wasm-tools parser rejects these negative modules before it can
# emit the manifest. Retry with only the identified assertions elided.
WAST_PARSER_LIMITS = {
    "core/align.wast": (
        "i64 constant out of range",
        {"offset out of range", "alignment must not be larger than natural"},
        b"offset=0xFFFF_FFFF_FFFF_FFFF",
        "json-from-wast rejects the u64-max offset for a memory32 operand",
    ),
    "gc/type-subtyping.wast": (
        'expected `(`',
        {"multiple supertypes"},
        b"(sub $parent1 $parent2 (struct))",
        "json-from-wast cannot represent a subtype with two supertypes",
    ),
}
TEXT_SUITES = {"core/annotations.wast", "core/comments.wast", "core/utf8-invalid-encoding.wast"}

NODE_HARNESS = r"""
const fs = require('fs');
const path = require('path');

const manifestPath = process.argv[2];
const origDir = process.argv[3];
const optDir = process.argv[4];
const rtDir = process.argv[5];
const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));

function makeSpectest() {
  return {
    print: () => {},
    print_i32: () => {},
    print_i64: () => {},
    print_f32: () => {},
    print_f64: () => {},
    print_i32_f32: () => {},
    print_f64_f64: () => {},
    global_i32: new WebAssembly.Global({ value: 'i32', mutable: false }, 666),
    global_i64: new WebAssembly.Global({ value: 'i64', mutable: false }, 666n),
    global_f32: new WebAssembly.Global({ value: 'f32', mutable: false }, 666.6),
    global_f64: new WebAssembly.Global({ value: 'f64', mutable: false }, 666.6),
    table: new WebAssembly.Table({ initial: 10, maximum: 20, element: 'anyfunc' }),
    memory: new WebAssembly.Memory({ initial: 1, maximum: 2 }),
  };
}

function parseArg(a) {
  switch (a.type) {
    case 'i32': return (Number(a.value) | 0);
    case 'i64': return BigInt.asIntN(64, BigInt(a.value));
    case 'f32': {
      const buf = new ArrayBuffer(4);
      new DataView(buf).setUint32(0, Number(a.value) >>> 0, true);
      return new DataView(buf).getFloat32(0, true);
    }
    case 'f64': {
      const buf = new ArrayBuffer(8);
      new DataView(buf).setBigUint64(0, BigInt.asUintN(64, BigInt(a.value)), true);
      return new DataView(buf).getFloat64(0, true);
    }
    case 'externref':
      return a.value === 'null' ? null : { externId: String(a.value) };
    case 'funcref':
    case 'anyref':
    case 'eqref':
    case 'i31ref':
    case 'structref':
    case 'arrayref':
    case 'nullref':
    case 'nullfuncref':
    case 'nullexternref':
      return a.value === 'null' ? null : undefined;
    default:
      return undefined;
  }
}

function normVal(v) {
  if (Array.isArray(v)) return v.map(normVal);
  if (typeof v === 'bigint') return 'i64:' + v.toString();
  if (typeof v === 'number') {
    if (Number.isNaN(v)) return 'NaN';
    if (Object.is(v, -0)) return '-0';
    return 'num:' + String(v);
  }
  if (v === null) return 'null';
  if (v === undefined) return 'void';
  if (typeof v === 'function') return 'func';
  if (typeof v === 'object') return 'ref';
  return String(v);
}

async function runSuite() {
  const imports = [makeSpectest(), makeSpectest()].map(spectest => ({ __proto__: null, spectest }));
  const named = [new Map(), new Map()];
  const definitions = new Map();
  let current = [null, null];
  let checked = 0, traps = 0, linkChecks = 0, validated = 0, skipped = 0;

  function loadPair(cmd) {
    const optimized = path.join(optDir, cmd.filename);
    if (!fs.existsSync(optimized)) { skipped++; return null; }
    const original = fs.readFileSync(path.join(origDir, cmd.filename));
    if (!WebAssembly.validate(original)) { skipped++; return null; }
    const binaries = [['Round-trip', path.join(rtDir, cmd.filename)], ['Optimized', optimized]];
    const [, opt] = binaries.map(([variant, file]) => {
      try {
        return new WebAssembly.Module(fs.readFileSync(file));
      } catch (e) {
        throw new Error(variant + ' spec module failed V8 validate: ' + cmd.filename + ': ' + e.message);
      }
    });
    validated++;
    return [new WebAssembly.Module(original), opt];
  }

  function instantiatePair(pair, cmd) {
    const outcomes = pair.map((module, i) => {
      try {
        return { instance: new WebAssembly.Instance(module, imports[i]) };
      } catch (e) {
        return { error: e.name, message: e.message };
      }
    });
    const [a, b] = outcomes;
    if (cmd.type === 'assert_uninstantiable') {
      if (a.error !== 'RuntimeError' || b.error !== a.error || b.message !== a.message) {
        throw new Error(`Instantiation trap mismatch at line ${cmd.line}: ${JSON.stringify(outcomes)}`);
      }
      traps++;
    } else if (cmd.type === 'assert_unlinkable') {
      if (!['LinkError', 'TypeError'].includes(a.error) || b.error !== a.error) {
        throw new Error(`Linking mismatch at line ${cmd.line}: ${JSON.stringify(outcomes)}`);
      }
      linkChecks++;
    } else {
      if (a.error && a.error === b.error && ['LinkError', 'TypeError'].includes(a.error)) {
        skipped++;
        return [null, null];
      }
      if (a.error || b.error) {
        throw new Error(`Unexpected instantiation failure at line ${cmd.line}: ${JSON.stringify(outcomes)}`);
      }
      return outcomes.map(result => result.instance);
    }
  }

  for (const cmd of manifest.commands) {
    if (['module', 'module_definition', 'module_instance', 'assert_uninstantiable', 'assert_unlinkable'].includes(cmd.type)) {
      const pair = cmd.type === 'module_instance' ? definitions.get(cmd.module) : loadPair(cmd);
      if (cmd.type === 'module_definition') {
        definitions.set(cmd.name, pair);
      } else if (cmd.type === 'module' || cmd.type === 'module_instance') {
        current = pair ? instantiatePair(pair, cmd) : [null, null];
        const name = cmd.name ?? cmd.instance;
        if (name) {
          named.forEach((instances, i) => instances.set(name, current[i]));
        }
      } else if (pair) {
        // A failed instantiation can still mutate an already imported table or memory.
        instantiatePair(pair, cmd);
      }
    } else if (cmd.type === 'register') {
      imports.forEach((namespace, i) => {
        const src = cmd.name ? named[i].get(cmd.name) : current[i];
        if (src) namespace[cmd.as] = src.exports;
      });
    } else if (['assert_return', 'assert_trap', 'action'].includes(cmd.type) && cmd.action) {
      const [inst1, inst2] = cmd.action.module ? named.map(m => m.get(cmd.action.module)) : current;
      if (!inst1 || !inst2) { skipped++; continue; }
      const exp1 = inst1.exports[cmd.action.field];
      const exp2 = inst2.exports[cmd.action.field];
      const rawArgs = cmd.action.args || [];
      const args = rawArgs.map(parseArg);
      if (args.some(x => x === undefined)) { skipped++; continue; }
      function evaluate(exp) {
        try {
          const value = cmd.action.type === 'get' ? exp.value : exp(...args);
          return { value: normVal(value) };
        } catch (e) {
          return { error: e.name, message: e.message };
        }
      }
      if (exp1 === undefined || exp2 === undefined) {
        throw new Error('Missing export at line ' + cmd.line + ': ' + cmd.action.field);
      }
      const result1 = evaluate(exp1), result2 = evaluate(exp2);
      // The JS embedding cannot invoke functions with v128 parameters/results.
      if (result1.error === 'TypeError' && result2.error === 'TypeError') { skipped++; continue; }
      const n1 = JSON.stringify(result1), n2 = JSON.stringify(result2);
      if (n1 !== n2) {
        throw new Error(`${cmd.type} mismatch at line ${cmd.line} ${cmd.action.field}(${JSON.stringify(rawArgs)}): orig=${n1} opt=${n2}`);
      }
      if (cmd.type === 'assert_return') {
        if (result1.error) throw new Error(`Unexpected error at line ${cmd.line}: ${n1}`);
        checked++;
      } else if (cmd.type === 'assert_trap') {
        if (result1.error !== 'RuntimeError') throw new Error(`Expected trap at line ${cmd.line}: ${n1}`);
        traps++;
      }
    }
  }
  console.log(JSON.stringify({ checked, traps, linkChecks, validated, skipped }));
}

runSuite().catch(e => { console.error(e.stack || String(e)); process.exit(1); });
"""


def compile_suite(wasm_tools, suite_id, source, orig_dir, manifest_path):
    def convert(wast):
        return run([
            wasm_tools, "json-from-wast", str(wast),
            "--wasm-dir", str(orig_dir), "-o", str(manifest_path),
        ], check=False)

    result = convert(source)
    limit = WAST_PARSER_LIMITS.get(suite_id)
    if result.returncode == 0 or limit is None or limit[0] not in result.stderr:
        return result, []
    _, expected, operand, reason = limit
    omitted = []
    original = source.read_bytes()

    def omit(match):
        case = match[0]
        if operand not in case or match[1].decode() not in expected:
            return case
        line = original.count(b"\n", 0, match.start()) + 1
        omitted.append(f"{suite_id}:{line}: {reason} ({match[1].decode()})")
        return b"\n" * case.count(b"\n")

    filtered = re.sub(
        rb'(?m)^\(assert_invalid\r?\n(?:[ \t][^\n]*\n)*?^  "([^"\r\n]+)"\r?\n\)',
        omit, original,
    )
    if len(omitted) != len(expected):
        return result, []
    copy = orig_dir.parent / source.name
    copy.write_bytes(filtered)
    return convert(copy), omitted


def discover_wast_files(spec_dir: Path):
    core_dir = spec_dir / "test" / "core"
    found = []
    if core_dir.exists():
        for p in sorted(core_dir.glob("*.wast")):
            found.append(("core", p))
    gc_dir = core_dir / "gc"
    if gc_dir.exists():
        for p in sorted(gc_dir.glob("*.wast")):
            found.append(("gc", p))
    return found


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--spec-dir", required=True, help="Path to WebAssembly/spec checkout")
    parser.add_argument("--suite", action="append", help="Run only the named suite under spec/test")
    parser.add_argument("--jobs", type=int, default=4, help="Concurrent static validation suites")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")

    selected = [
        f"core/{name}" if name.startswith("gc/") else name
        for name in (args.suite or [])
    ]
    if not verify_static(args.spec_dir, selected, jobs=args.jobs):
        raise SystemExit("WebAssembly spec static validation gate failed")

    wasm_tools = shutil.which("wasm-tools")
    if not wasm_tools:
        raise SystemExit("wasm-tools is required to run verify_spec.py")

    cli = find_cli_cmd()
    node = ["node"]
    if "--experimental-wasm-exnref " in run(["node", "--v8-options"]).stdout:
        node.append("--experimental-wasm-exnref")
    spec_dir = Path(args.spec_dir).resolve()
    provenance = regression_tools(cli, wasm_tools, spec_dir)
    suites = discover_wast_files(spec_dir)
    if not suites:
        raise SystemExit(f"No .wast files found under {spec_dir / 'test' / 'core'}")
    if selected:
        suites = [
            (cat, path) for cat, path in suites
            if path.relative_to(spec_dir / "test").as_posix() in selected
        ]
        if not suites:
            return

    total_suites = 0
    total_modules = 0
    total_v8_modules = 0
    total_asserts = 0
    total_traps = 0
    total_link_checks = 0
    total_runtime_skips = 0
    total_malformed_text = 0
    total_malformed_binary = 0
    total_before_bytes = 0
    total_after_bytes = 0
    skipped_suites = []
    parser_limits = []

    with tempfile.TemporaryDirectory(prefix="moon-wasm-opt-spec-", dir=OUT) as tmp_str:
        tmp = Path(tmp_str)
        harness_js = tmp / "harness.js"
        harness_js.write_text(NODE_HARNESS, encoding="utf-8")

        for category, wast_path in suites:
            suite_id = f"{category}/{wast_path.name}"
            is_baseline = (
                (category == "core" and wast_path.name in BASELINE_CORE_SUITES)
                or (category == "gc" and wast_path.name in BASELINE_GC_SUITES)
            )
            suite_dir = tmp / f"{category}_{wast_path.stem}"
            orig_dir = suite_dir / "orig"
            rt_dir = suite_dir / "rt"
            opt_dir = suite_dir / "opt"
            orig_dir.mkdir(parents=True)
            rt_dir.mkdir(parents=True)
            opt_dir.mkdir(parents=True)
            manifest_path = suite_dir / "manifest.json"

            conv, omitted = compile_suite(wasm_tools, suite_id, wast_path, orig_dir, manifest_path)
            parser_limits.extend(omitted)
            if conv.returncode != 0:
                reason = next(iter(conv.stderr.strip().splitlines()), "unknown parser error")
                if is_baseline:
                    raise RuntimeError(f"Baseline suite failed conversion: {suite_id}\n{conv.stderr}")
                print(f"[SKIP] {suite_id}: {reason}")
                skipped_suites.append((suite_id, f"wasm-tools: {reason}"))
                continue

            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            suite_modules = 0
            suite_before = 0
            suite_after = 0
            malformed_text = 0
            malformed_binary = 0
            skip_suite_reason = None

            for cmd in manifest.get("commands", []):
                if (
                    suite_id in TEXT_SUITES
                    and cmd["type"] == "assert_malformed"
                    and cmd.get("module_type") == "text"
                ):
                    wat = orig_dir / cmd["filename"]
                    rejected = run([
                        wasm_tools, "parse", str(wat), "-o", str(suite_dir / "rejected.wasm"),
                    ], check=False).returncode != 0
                    if rejected:
                        malformed_text += 1
                    elif suite_id == "core/utf8-invalid-encoding.wast" and rb"\u{1__F600}" in wat.read_bytes():
                        parser_limits.append(
                            f"{suite_id}:{cmd['line']}: wasm-tools parse accepts consecutive underscores in a Unicode escape"
                        )
                    else:
                        raise RuntimeError(f"wasm-tools accepted malformed text: {suite_id}:{cmd['line']}")
                if suite_id == "core/align.wast" and cmd.get("text") == "malformed memop flags":
                    src = orig_dir / cmd["filename"]
                    rejected = run([
                        *cli, "roundtrip", str(src), "--out", str(rt_dir / src.name),
                    ], check=False)
                    if rejected.returncode == 0 or "invalid memory argument flags" not in rejected.stdout + rejected.stderr:
                        raise RuntimeError(f"Decoder did not reject reserved memarg flags: {suite_id}:{cmd['line']}")
                    malformed_binary += 1
                if cmd["type"] not in {"module", "module_definition", "assert_uninstantiable", "assert_unlinkable"}:
                    continue
                fname = cmd["filename"]
                src_wasm = orig_dir / fname
                if cmd.get("module_type") == "text":
                    src_wasm = src_wasm.with_suffix(".wasm")
                    run([wasm_tools, "parse", str(orig_dir / fname), "-o", str(src_wasm)])
                    fname = src_wasm.name
                    cmd["filename"] = fname
                # Verify source itself is valid under wasm-tools validate
                validation = run([wasm_tools, "validate", str(src_wasm)], check=False)
                if validation.returncode != 0:
                    if is_baseline:
                        raise RuntimeError(f"Baseline module failed validation: {suite_id}:{cmd['line']}\n{validation.stderr}")
                    continue

                rt_wasm = rt_dir / fname
                opt_wasm = opt_dir / fname

                # 1. Lossless round-trip + wasm-tools validate
                rt_res = run([*cli, "roundtrip", str(src_wasm), "--out", str(rt_wasm)], check=False)
                if rt_res.returncode != 0:
                    err = (rt_res.stderr or rt_res.stdout).strip()
                    if is_baseline:
                        raise RuntimeError(f"Baseline suite failed roundtrip {suite_id} ({fname}): {err}")
                    skip_suite_reason = f"decoder unsupported proposal ({err})"
                    break
                run([wasm_tools, "validate", str(rt_wasm)])

                # 2. Optimize with -Oz --converge and validate the binary.
                run([*cli, "opt", str(src_wasm), "--out", str(opt_wasm), "-Oz", "--converge"])
                run([wasm_tools, "validate", str(opt_wasm)])
                run([*cli, "validate", str(opt_wasm)])

                suite_before += src_wasm.stat().st_size
                suite_after += opt_wasm.stat().st_size
                suite_modules += 1

            if skip_suite_reason is not None:
                print(f"[SKIP] {suite_id}: {skip_suite_reason}")
                skipped_suites.append((suite_id, skip_suite_reason))
                continue

            # 3. V8 validation and runtime equivalence for embeddable actions.
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            node_res = run([
                *node, str(harness_js), str(manifest_path), str(orig_dir), str(opt_dir), str(rt_dir),
            ])
            stats = json.loads(node_res.stdout.strip().splitlines()[-1])
            checked = int(stats["checked"])
            total_suites += 1
            total_modules += suite_modules
            total_v8_modules += stats["validated"]
            total_asserts += checked
            total_traps += stats["traps"]
            total_link_checks += stats["linkChecks"]
            total_runtime_skips += stats["skipped"]
            total_malformed_text += malformed_text
            total_malformed_binary += malformed_binary
            total_before_bytes += suite_before
            total_after_bytes += suite_after
            print(f"[SPEC OK] {suite_id}: modules={suite_modules}, assert_return={checked}, "
                  f"traps={stats['traps']}, unlinkable={stats['linkChecks']}, malformed_text={malformed_text}, "
                  f"malformed_binary={malformed_binary}, V8 skips={stats['skipped']}")

    saved = total_before_bytes - total_after_bytes
    saved_pct = round(saved * 100.0 / total_before_bytes, 2) if total_before_bytes > 0 else 0.0
    lines = [
        "",
        "## Official WebAssembly `spec/test/core` + GC Regression Oracle",
        "",
        *(f"- {key}: {value}" for key, value in provenance.items()),
        f"- **Official `.wast` suites**: {total_suites}/{len(suites)} processed, {len(skipped_suites)} skipped",
        f"- **Round-trip and optimized modules validated**: {total_modules} by wasm-tools, {total_v8_modules} by V8",
        f"- **V8 runtime equivalence**: {total_asserts} returns, {total_traps} traps (including failed instantiation), {total_link_checks} link failures, {total_runtime_skips} skipped module/action checks",
        f"- **Malformed quoted text rejected by wasm-tools parse in the three text suites**: {total_malformed_text}",
        f"- **Malformed memarg binaries rejected by the decoder**: {total_malformed_binary}",
        f"- **Aggregate spec binary size**: `{total_before_bytes}` B -> `{total_after_bytes}` B (saved `{saved}` B / `{saved_pct}%`)",
    ]
    if skipped_suites:
        skipped_str = ", ".join(f"{sid} ({why})" for sid, why in skipped_suites[:12])
        if len(skipped_suites) > 12:
            skipped_str += f", ... (+{len(skipped_suites) - 12} more)"
        lines.append(f"- **Skipped suites**: {skipped_str}")
    lines.extend(f"- **Parser limitation**: {reason}" for reason in parser_limits)
    lines.append("")
    summary = "\n".join(lines)
    if not args.suite:
        (OUT / "spec-summary.md").write_text(summary, encoding="utf-8")
    print(summary)


if __name__ == "__main__":
    main()
