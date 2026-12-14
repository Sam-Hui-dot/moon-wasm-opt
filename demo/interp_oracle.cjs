"use strict";

const fs = require("node:fs");
const dv = new DataView(new ArrayBuffer(8));
const externs = new Map();
function argument(x) {
  if (x === null) return null;
  if (x.type === "externref" || x.type === "anyref") {
    if (!externs.has(x.value)) externs.set(x.value, {externId: x.value});
    return externs.get(x.value);
  }
  const bits = BigInt(x.value);
  switch (x.type) {
    case "i32": return Number(BigInt.asIntN(32, bits));
    case "i64": return BigInt.asIntN(64, bits);
    case "f32": dv.setUint32(0, Number(bits)); return dv.getFloat32(0);
    case "f64": dv.setBigUint64(0, bits); return dv.getFloat64(0);
  }
  throw new Error("unsupported argument " + x.type);
}
function value(v, type) {
  if (v === null) return {type: "null", value: "null"};
  if (type === "externref")
    return {type, value: v?.externId ?? "ref"};
  if (type === "anyref" && typeof v === "object" && Object.hasOwn(v, "externId"))
    return {type, value: v.externId};
  if (typeof v === "function") return {type: "funcref", value: "ref"};
  if (typeof v === "object") {
    if (Object.hasOwn(v, "externId")) return {type: "externref", value: v.externId};
    return {type: "gcref", value: "ref"};
  }
  if (typeof v === "bigint") return {type: "i64", value: BigInt.asUintN(64, v).toString()};
  if (typeof v !== "number") throw new Error("unexpected JS result " + String(v));
  if (type === "i31ref") return {type, value: String(v)};
  if (type === "f32" || type === "f64") {
    const f32 = type === "f32";
    if (f32) dv.setFloat32(0, v); else dv.setFloat64(0, v);
    return {type, value: String(f32 ? dv.getUint32(0) : dv.getBigUint64(0))};
  }
  return {type: "i32", value: String(v >>> 0)};
}
function failure(error) {
  const msg = String(error.message || error);
  if (error instanceof WebAssembly.LinkError) return {trap: "link-error", error: msg};
  if (error instanceof WebAssembly.Exception) return {trap: "uncaught-exception"};
  if (error instanceof RangeError && /stack/i.test(msg)) return {trap: "stack-exhausted"};
  if (!(error instanceof WebAssembly.RuntimeError)) return {error: msg, name: error.name};
  const patterns = [
    [/out of bounds memory|memory access out of bounds|data segment.*out of bounds/i, "memory-out-of-bounds"],
    [/table index is out of bounds|table out of bounds|element segment.*out of bounds/i, "table-out-of-bounds"],
    [/array element access out of bounds|array out of bounds/i, "array-out-of-bounds"],
    [/null function or function signature mismatch/i, "indirect-call"],
    [/null dereference|null reference|dereferencing a null pointer/i, "null-reference"],
    [/illegal cast|cast failure/i, "cast-failure"],
    [/divide by zero|remainder by zero/i, "integer-divide-by-zero"],
    [/divide result unrepresentable/i, "integer-overflow"],
    [/float unrepresentable|float-to-integer/i, "float-trunc"],
    [/unreachable/i, "unreachable"],
  ];
  for (const [pattern, trap] of patterns) if (pattern.test(msg)) return {trap, message:msg};
  return {error: msg};
}

// A Wasm-to-Wasm import preserves the signature of a v128 export. Split each
// vector at the JS boundary into two i64s, and reinterpret floats as bits to
// avoid quieting signaling NaNs. Only numeric signatures use this adapter.
const code = {i32: 0x7f, i64: 0x7e, f32: 0x7d, f64: 0x7c, v128: 0x7b};
const boundary = {i32: [0x7f], i64: [0x7e], f32: [0x7f], f64: [0x7e], v128: [0x7e, 0x7e]};
const adapters = new Map();
function leb(n) {
  return n < 128 ? [n] : [128 | (n & 127), ...leb(n >>> 7)];
}
function vec(bytes) { return [...leb(bytes.length), ...bytes]; }
function adapter(params, results) {
  const key = JSON.stringify([params, results]);
  if (adapters.has(key)) return adapters.get(key);
  const input = params.flatMap(t => boundary[t]);
  const types = [2, 0x60, ...vec(params.map(t => code[t])), ...vec(results.map(t => code[t])),
    0x60, ...vec(input), ...vec(results.flatMap(t => boundary[t]))];
  const body = [...leb(results.length), ...results.flatMap(t => [1, code[t]])];
  let i = 0;
  const get = j => [0x20, ...leb(j)];
  for (const t of params) {
    body.push(...get(i++));
    if (t === "v128") body.push(0xfd, 0x12, ...get(i++), 0xfd, 0x1e, 1);
    if (t === "f32") body.push(0xbe);
    if (t === "f64") body.push(0xbf);
  }
  body.push(0x10, 0);
  for (let j = results.length - 1; j >= 0; j--) body.push(0x21, ...leb(i+j));
  for (const t of results) {
    body.push(...get(i));
    if (t === "v128") body.push(0xfd, 0x1d, 0, ...get(i), 0xfd, 0x1d, 1);
    if (t === "f32") body.push(0xbc);
    if (t === "f64") body.push(0xbd);
    i++;
  }
  body.push(0x0b);
  const module = new WebAssembly.Module(Uint8Array.from([
    0,97,115,109,1,0,0,0, 1,...vec(types), 2,...vec([1,1,109,1,102,0,0]),
    3,...vec([1,1]), 7,...vec([1,1,102,0,1]), 10,...vec([1,...vec(body)])
  ]));
  adapters.set(key, module);
  return module;
}
function numericCall(fn, args, types, trap) {
  const params = args.map(a => a.type);
  const input = args.flatMap(a => a.type === "v128" ? a.value.split(":").map(BigInt) :
    [a.type === "i64" || a.type === "f64" ? BigInt(a.value) : Number(a.value)]);
  // Trap assertions have no result annotation. Resolve the signature before
  // invocation, so a side-effecting function is always executed at most once.
  for (const outputs of trap ? [[], ["v128"], ["i32"], ["i64"], ["f32"], ["f64"]] : [types]) {
    let wrapper;
    try {
      wrapper = new WebAssembly.Instance(adapter(params, outputs), {m: {f: fn}});
    } catch (e) {
      if (e instanceof WebAssembly.LinkError) continue;
      throw e;
    }
    const out = [wrapper.exports.f(...input)].flat();
    let i = 0;
    const word = () => String(BigInt.asUintN(64, out[i++]));
    return {results: outputs.map(type => ({type, value: type === "v128" ? word()+":"+word() :
      type.endsWith("64") ? word() : String(out[i++] >>> 0)}))};
  }
  throw new Error("No matching adapter for " + params + " -> " + types);
}

// JS cannot materialize exnref. Test for null within Wasm, preserving the
// distinction between nullable exn and its bottom type.
function exceptionNull(fn) {
  for (const type of [0x69, 0x74]) {
    const types = [2, 0x60, 0, 1, type, 0x60, 0, 1, 0x7f];
    const module = new WebAssembly.Module(Uint8Array.from([
      0,97,115,109,1,0,0,0, 1,...vec(types), 2,...vec([1,1,109,1,102,0,0]),
      3,...vec([1,1]), 7,...vec([1,1,102,0,1]), 10,...vec([1,5,0,0x10,0,0xd1,0x0b])
    ]));
    let wrapper;
    try { wrapper = new WebAssembly.Instance(module, {m:{f:fn}}); }
    catch (e) {
      if (e instanceof WebAssembly.LinkError) continue;
      throw e;
    }
    return {results:[value(wrapper.exports.f() ? null : {}, "exnref")]};
  }
  throw new Error("No matching exception reference adapter");
}

function actionResult(instance, action) {
  const args = action.args || [];
  const types = action.types;
  try {
    if (action.func !== undefined && (types.includes("v128") ||
        args.some(a => a?.type === "v128") ||
        (action.type === "assert_return" && args.every(a => a && code[a.type]) &&
         types.every(t => code[t]) && args.some(a => a.type.startsWith("f"))))) {
      return numericCall(instance.exports[action.func], args, types, action.type === "assert_trap");
    }
    const result = action.global !== undefined
      ? instance.exports[action.global].value
      : instance.exports[action.func](...args.map(argument));
    const results = result === undefined ? [] : Array.isArray(result) ? result : [result];
    return {results: results.map((v, j) => value(v, types[j]))};
  } catch (error) {
    if (error instanceof TypeError && /incompatible.*type|type incompatibility/i.test(error.message)) {
      // V8 rejects these JS signatures before entering the guest.
      try {
        if (action.type === "assert_trap" && args.every(a => a && code[a.type]))
          return numericCall(instance.exports[action.func], args, types, true);
        if (args.length === 0 && types.length === 1 && ["refnull","exnref","nullexnref"].includes(types[0]))
          return exceptionNull(instance.exports[action.func]);
      } catch (e) { return failure(e); }
    }
    return failure(error);
  }
}
function instantiate(path, imports) {
  const mod = path instanceof WebAssembly.Module ? path : new WebAssembly.Module(fs.readFileSync(path));
  // Missing namespaces otherwise raise a JS TypeError instead of LinkError.
  for (const entry of WebAssembly.Module.imports(mod))
    if (!Object.hasOwn(imports, entry.module)) imports[entry.module] = Object.create(null);
  return new WebAssembly.Instance(mod, imports);
}
function session(job) {
  const imports = Object.create(null);
  imports.spectest = instantiate(job.host, Object.create(null)).exports;
  const named = new Map();
  const definitions = new Map();
  let current;
  return job.commands.map(cmd => {
    try {
      if (cmd.type === "module_definition") {
        definitions.set(cmd.name, new WebAssembly.Module(fs.readFileSync(cmd.path)));
        return {ok:true};
      }
      if (cmd.path !== undefined || cmd.type === "module_instance") {
        const inst = instantiate(cmd.path ?? definitions.get(cmd.module), imports);
        if (cmd.type === "module" || cmd.type === "module_instance") {
          current = inst;
          if (cmd.name != null) named.set(cmd.name, inst);
        }
        return {ok:true};
      }
      const inst = cmd.module == null ? current : named.get(cmd.module);
      if (cmd.type === "register") {
        imports[cmd.as] = inst.exports;
        return {ok:true};
      }
      return actionResult(inst, cmd);
    } catch (error) { return failure(error); }
  });
}
function evaluate(job) {
  try {
    const instance = instantiate(job.path, Object.create(null));
    return {actions: job.actions.map((action, i) =>
      actionResult(instance, {...action, types:job.types[i]}))};
  } catch (error) { return failure(error); }
}
const input = JSON.parse(fs.readFileSync(0, "utf8"));
console.log(JSON.stringify(Array.isArray(input) ? input.map(evaluate) : session(input)));
