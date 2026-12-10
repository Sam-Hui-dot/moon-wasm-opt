"use strict";

function nativeArgument(arg) {
  if (arg === null || (arg.type === "null" && arg.value === "null")) return null;
  const bits = BigInt(arg.value);
  const view = new DataView(new ArrayBuffer(8));
  switch (arg.type) {
    case "i32": return Number(BigInt.asIntN(32, bits));
    case "i64": return BigInt.asIntN(64, bits);
    case "f32":
      view.setUint32(0, Number(BigInt.asUintN(32, bits)));
      return view.getFloat32(0);
    case "f64":
      view.setBigUint64(0, BigInt.asUintN(64, bits));
      return view.getFloat64(0);
    default: throw new TypeError("Unknown argument type " + arg.type);
  }
}

function nativeResult(value) {
  if (value === undefined) return [];
  const values = Array.isArray(value) ? value : [value];
  return values.map(v => {
    if (typeof v === "bigint") return v + "n";
    if (typeof v === "function") return "funcref";
    if (typeof v === "number") {
      if (Object.is(v, -0)) return "-0";
      if (!Number.isFinite(v)) return String(v);
    }
    if (typeof v === "object" && v !== null) return "reference";
    return v;
  });
}

self.onmessage = async ({ data: { engine, b64, action } }) => {
  try {
    if (engine === "moonbit") {
      importScripts("./moon-wasm-opt.js");
      self.postMessage(globalThis.MoonWasmOpt.runExport(b64, action));
      return;
    }
    const bytes = Uint8Array.from(atob(b64), char => char.charCodeAt(0));
    const { instance } = await WebAssembly.instantiate(bytes);
    const fn = instance.exports[action.func];
    if (typeof fn !== "function") throw new Error("Unknown function export " + action.func);
    self.postMessage({ ok: true, results: nativeResult(fn(...action.args.map(nativeArgument))) });
  } catch (error) {
    self.postMessage({ ok: false, error: error.message });
  }
};
