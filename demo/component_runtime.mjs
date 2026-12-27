// Pass each complete binary to jco. Only its generated instantiator links
// modules, manages resources and selects the canonical ABI adapters.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";
import { transpile } from "./out/jco/node_modules/@bytecodealliance/jco/dist/api.js";
import { WASIShim } from "./out/jco/node_modules/@bytecodealliance/preview2-shim/dist/common/instantiation.js";

function unreachable(fn) {
  assert.throws(fn, e => e instanceof WebAssembly.RuntimeError && /unreachable/.test(e.message));
  return "unreachable";
}

function resources({ X, Z, add, consume, KebabCase }) {
  const x = new X(10);
  const values = [x.getA()];
  x.setA(7);
  values.push(x.getA());
  const moved = X.add(x, 3);
  values.push(moved.getA());
  consume(moved);
  values.push(KebabCase.takeOwned(new KebabCase(21)));
  const drops = [Z.numDropped()];
  {
    using a = new Z(5);
    using b = new Z(6);
    const sum = add(a, b);
    values.push(a.getA(), b.getA(), sum.getA());
    drops.push(Z.numDropped());
    sum[Symbol.dispose]();
    drops.push(Z.numDropped());
  } // Deterministic scope exit, independent of GC scheduling.
  drops.push(Z.numDropped());
  assert.deepEqual(values, [10, 7, 10, 21, 5, 6, 11]);
  assert.deepEqual(drops, [1, 1, 2, 4]);
  return { values, drops };
}

function probe(name, e, log) {
  const seeds = [1, 3, 8, 19];
  const fib = f => [0, 1, 10, 25].map(n => f(n));
  const text = "🚀🚀🚀 𠈄𓀀";
  switch (name) {
    case "minimal": return [e.answer()];
    case "interfaces": return [e.answer(), e.stats.count()];
    case "qualified": return [e.answer()];
    case "nested": return [e.read()];
    case "arithmetic":
    case "gc-nested": return [-2147483648, -73, 0, 1, 42, 2147483647].map(n => e.compute(n));
    case "linear": return fib(e.compute);
    case "self-gc": return [fib(e.fib), [0, 1, 42, -1337, 99999].map(x => e.checksum(x))];
    case "pair-gc": return seeds.map(x => [e.tla(x), e.zk(x)]);
    case "moon-tla":
    case "moon-zk":
    case "wasi-cli": return { shimTrap: unreachable(e.run) };
    case "abi": {
      const ok = e.api.choose({ tag: "move", val: { x: -7, y: 8 } });
      assert.deepEqual(ok, { x: -4, y: 11 });
      let err;
      assert.throws(() => e.api.choose({ tag: "deny", val: 12 }),
        ex => (err = ex.payload) === 15);
      assert.deepEqual(log, [["adjust", [-7], -4], ["adjust", [8], 11],
                             ["adjust", [12], 15], ["adjust", [0], 3]]);
      const post = e.calls();
      assert.equal(post, 2);
      return { ok, err, post, trap: unreachable(e.fail) };
    }
    case "adder": {
      const result = [e.add.add(1, 41), e.add.add(0xffffffff, 2)];
      assert.deepEqual(result, [42, 1]);
      return result;
    }
    case "strings": {
      e.testImports();
      assert.deepEqual(log, [["takeBasic", ["latin utf16"], null], ["returnUnicode", [], text]]);
      const values = [e.returnEmpty(), e.roundtrip(text), e.roundtrip("a\0月")];
      assert.deepEqual(values, ["", text, "a\0月"]);
      return values;
    }
    case "lists": {
      const bytes = e.allocatedBytes();
      const api = e.test;
      api.listParam4([["foo", "bar"], ["baz"]]);
      const values = [[...api.listRoundtrip(Uint8Array.of(8, 0, 255, 7).subarray(1, 3))],
                      [...api.emptyListResult()], api.listResult3(), api.stringRoundtrip(text)];
      assert.equal(e.allocatedBytes(), bytes);
      assert.deepEqual(values, [[0, 255], [], ["hello,", "world!"], text]);
      return values;
    }
    case "resources": return resources(e.exports);
    default: throw Error("missing probe for " + name);
  }
}

async function execute(name, bytes, path) {
  const { files } = await transpile(bytes, { name: "app", instantiation: "sync", typescript: false });
  writeFileSync(path, files["app.js"]);
  const { instantiate } = await import(pathToFileURL(path));
  const log = [];
  const record = (key, fn) => (...args) => {
    const value = fn(...args);
    log.push([key, args, value ?? null]);
    return value;
  };
  const host = new WASIShim({ sandbox: { preopens: {}, env: {}, args: [], enableNetwork: false } })
    .getImportObject();
  Object.assign(host, {
    "test:strings/imports": {
      takeBasic: record("takeBasic", () => {}),
      returnUnicode: record("returnUnicode", () => "🚀🚀🚀 𠈄𓀀"),
    },
    "test:lists/test": new Proxy({}, { get: (_, k) => () => { throw Error("unexpected call " + k); } }),
    imports: { Y: class { constructor() { throw Error("unexpected Y"); } } },
    adjust: { default: record("adjust", x => x + 3) },
    "sprint:qualified/clock": { now: record("now", () => 17) },
    settings: { enabled: record("enabled", () => true) },
    inputs: { notify: record("notify", () => {}) },
  });
  const instance = instantiate(file => new WebAssembly.Module(files[file]), host);
  return { result: probe(name, instance, log), log };
}

const manifest = process.argv[2];
const report = {};
let index = 0;
for (const [name, paths] of Object.entries(JSON.parse(readFileSync(manifest, "utf8")))) {
  const hashes = {};
  for (const [key, file] of Object.entries(paths)) {
    const bytes = readFileSync(file);
    hashes[key] = createHash("sha256").update(bytes).digest("hex");
    try {
      const output = await execute(name, bytes, join(dirname(manifest), "probe" + index++ + ".mjs"));
      if (key === "original") report[name] = { output, hashes };
      else assert.deepEqual(output, report[name].output);
    } catch (error) {
      console.error(name, key);
      throw error;
    }
  }
}
console.log(JSON.stringify(report));
