// Node 24. Run after verify_external.py --download and a native release CLI build.
// Each cold sample has a new process and V8 module cache. Process startup,
// input I/O, assertions and JSON transport are outside the V8 timers.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir, cpus } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
const self = fileURLToPath(import.meta.url);
const cli = process.env.MOON_CURRENT_CLI ?? resolve(here, "../_build/native/release/build/cmd/main",
  process.platform === "win32" ? "main.exe" : "main");
// Optional previous native CLI participates in the same rotations and checks.
const baseline = process.env.MOON_BASELINE_CLI;
const tools = baseline ? ["baseline", "moon", "v133"] : ["moon", "v133"];
const flags = ["--all-features", "--disable-custom-descriptors", "--disable-compact-imports"];
const presets = ["-O1", "-O2", "-Oz"];
const kernels = JSON.parse(readFileSync(join(here, "w10-inputs.json"))).inputs;
const cases = {
  "moon-cel-gc": ["moon_cel_arena_gc.wasm", 8, "28b8b2651b598348bb16684a0ab379f7fa9cdd3b590d099251379eb60536b196"],
  "moon-cel-linear": ["moon_cel_arena_wasm.wasm", 8, "d5f22a804a58d3ea88cd5f39644fffc0006cf49dc1f314034220f27829256935"],
  mooncalc: ["web.wasm", 32, "d90ab2c28be51a3abfe5f730e9229932f48991e3617509ebf43e99c67cd3a529"],
  a3dfm: ["engine.wasm", 32, "dee8e51ca9cd49c499cd8bf82e3a6c2b22b1440386da2955d5d5a3877eccc522"],
  moonflac: ["browser.wasm", 256, "84a5994aea8c4e9a4d245d031c1855f2e72813a2bcb40595618372fab4b44202"],
  "kernel-wasm": ["moonbit-kernel-wasm.wasm", 512],
  "kernel-wasmgc": ["moonbit-kernel-wasmgc.wasm", 512],
};
const hotPreset = process.env.MOON_HOT_PRESET ?? "-O2";
const balanced = process.env.MOON_HOT_BALANCED === "1";
const hotBatches = balanced ? 72 : 24;
const extended = ["moon-cel-gc", "moonflac", "cutoff", "MoonJLS", "kernel-wasmgc", "self-lib-wasmgc"];
const defaults = Object.keys(cases);
Object.assign(cases, {
  cutoff: ["recalc.wasm", 96, "8a8b819f9d250ddd76c20b8645e10c09510f869eb201ed0cb7d4ceffbca42916"],
  MoonJLS: ["moonjls.wasm", 32, "0a52ef136f7526769b0cf54e40981fdd7649fcdaa75d2bf32c9251b884880e61"],
  "self-lib-wasmgc": ["moonbit-self-lib-wasmgc.wasm", 50],
});
const digest = bytes => createHash("sha256").update(bytes).digest("hex");

function workload(name) {
  if (name.startsWith("moon-cel")) {
    return { run: e => [0, 1, 2, 3, 4].map(i => e.arena_run(i, 5)) };
  }
  if (name === "mooncalc") {
    const grid = { A1: 1, B1: { formula: "=A1*2" }, C1: { formula: "=B1+1" }, E1: { formula: "=7*7" } };
    const reset = JSON.stringify({ grid, reset: true });
    const edit = JSON.stringify({ grid: { ...grid, A1: 5 }, changed: ["A1"] });
    const sum = JSON.stringify({ grid: { A1: 3, A2: 5 }, formula: "=SUM(A1:A2)*2" });
    return {
      options: { builtins: ["js-string"], importedStringConstants: "_" },
      run: e => [e.evaluate_json(sum), e.recalc_incremental_json(reset), e.recalc_incremental_json(edit)],
    };
  }
  if (name === "a3dfm") {
    const reset = [1, 11, 0, 0, 0], orb = Buffer.alloc(53);
    orb.set([2, 1]);
    for (const at of [26, 30, 34]) orb.writeInt32LE(65536, at);
    orb.fill(255, 50);
    return {
      imports: { agentfield: { metric() {} } },
      run(e) {
        function apply(cmd) {
          new Uint8Array(e.memory.buffer, 524288, cmd.length).set(cmd);
          return e.apply(cmd.length);
        }
        const a = apply(reset), b = apply(orb), len = e.canonical_digest();
        return [a, b, len, Buffer.from(e.memory.buffer, e.canonical_address(), len).toString("hex"),
          e.query(384, 240), e.query(700, 20), e.query(0, 0)];
      },
    };
  }
  if (name === "moonflac") {
    const frame = Buffer.from("ZkxhQ4AAACIAIAAgAAAAAACcA+gC8AAAAAAAAAAAAAAAAAAAAAAAAAAA//hlGAAfCkU4MMVuSrmKNq47imUFDJUi6un/dYyxxcNOvkSZYwaOHxETFRgaI35cfvn/lwA08/C+QRWJwzTQCfTKMYPAk70TJgqy50SdRyybDJUNqXVT6ZRjB4EneiZMFWXOiTqA3Hk=", "base64");
    let result;
    const moonflac = {
      input_length: () => frame.length, input_byte: i => frame[i],
      begin: (...args) => { result.push("begin", ...args); },
      layout: (...args) => { result.push("layout", ...args); },
      pcm_sample: (ch, i, v) => { result.push(ch, i, v); },
      bytes_begin: (k, n) => { result.push("bytes", k, n); },
      bytes_put: (i, b) => { result.push(i, b); },
      bytes_end: () => { result.push("end"); },
    };
    return { imports: { moonflac }, run(e) {
      result = [];
      const status = e.run_decode();
      return [status ?? null, result];
    }};
  }
  if (name === "cutoff" || name === "MoonJLS") {
    let stdout;
    const spectest = { print_char(c) { stdout += String.fromCodePoint(c); } };
    return { imports: { spectest }, run(e) {
      stdout = "";
      e._start();
      return stdout;
    }};
  }
  if (name === "self-lib-wasmgc") {
    return { run: (e, i) => e.self_opt_checksum([0, 1, 42, -1337, 99999][i % 5]) };
  }
  const fn = name === "kernel-wasm" ? "sum_weighted" : "gc_point_score";
  return { run: (e, i) => e[fn](4096 + (i & 31)) };
}

async function instantiate(name, file) {
  const { options, imports, run } = workload(name);
  const bytes = readFileSync(file);
  const start = performance.now();
  const mod = await WebAssembly.compile(bytes, options);
  const instance = await WebAssembly.instantiate(mod, imports);
  const cold = performance.now() - start;
  return { cold, run: i => run(instance.exports, i) };
}

function median(xs) {
  const a = xs.toSorted((x, y) => x - y);
  return (a[Math.floor((a.length - 1) / 2)] + a[Math.floor(a.length / 2)]) / 2;
}

function rotate(rows, round) {
  const i = round % rows.length;
  return rows.slice(i).concat(rows.slice(0, i));
}

async function measure(name, folder, inputs) {
  const [file, batch, pin] = cases[name];
  const src = join(pin ? inputs : join(here, "fixtures"), file);
  const source = readFileSync(src);
  assert.equal(digest(source), pin ?? kernels[file], file);
  const reference = await instantiate(name, src);
  const expected = Array.from({ length: batch }, (_, i) => reference.run(i));
  const variants = presets.flatMap(preset => tools.map(tool => ({
    tool, preset, path: join(folder, tool + preset + ".wasm"), opt: [],
  })));
  for (let round = 0; round <= 3; round++) {
    for (const row of rotate(variants, round)) {
      const moon = row.tool !== "v133";
      const exe = row.tool === "baseline" ? baseline : moon ? cli : "wasm-opt";
      const keep = name === "a3dfm" ? ["--keep-custom"] : [];
      const args = moon ? ["opt", src, row.preset, ...keep, "--out", row.path]
        : [row.preset, ...flags, src, "-o", row.path];
      rmSync(row.path, { force: true });
      const start = performance.now();
      execFileSync(exe, args, { stdio: "pipe" });
      const elapsed = performance.now() - start;
      const bytes = readFileSync(row.path);
      if (round === 0) {
        row.bytes = bytes.length;
        row.sha256 = digest(bytes);
      } else {
        assert.equal(digest(bytes), row.sha256);
        row.opt.push(elapsed);
      }
      const output = await instantiate(name, row.path);
      assert.deepEqual(Array.from({ length: batch }, (_, i) => output.run(i)), expected);
    }
  }
  const rows = [{ tool: "original", path: src, bytes: source.length, sha256: pin ?? kernels[file] }, ...variants];
  for (const row of rows) {
    row.cold = [];
    row.hot = [];
  }
  for (let round = 0; round <= 7; round++) {
    for (const row of rotate(rows, round)) {
      const child = JSON.parse(execFileSync(process.execPath, [self, "--cold", name, row.path]));
      assert.deepEqual(child.result, expected[0]);
      if (round) row.cold.push(child.cold);
    }
  }
  for (const row of rows) row.run = (await instantiate(name, row.path)).run;
  for (let round = 0; round < 21; round++) {
    for (const row of rotate(rows, round)) {
      const results = new Array(batch);
      const start = performance.now();
      for (let i = 0; i < batch; i++) results[i] = row.run(i);
      const elapsed = performance.now() - start;
      assert.deepEqual(results, expected, name + " " + row.tool + (row.preset ?? ""));
      if (round >= 7) row.hot.push(elapsed);
    }
  }
  return { name, file, batch, rows: rows.map(({ path, run, ...r }) => ({
    ...r, optimizer_ms: r.opt ? median(r.opt) : null, cold_ms: median(r.cold), hot_ms: median(r.hot),
  })) };
}

// Build each variant once. Rotate compilation and batch order across
// independent processes. Keep assertions outside the timed interval.
async function extendedHot(name, paths, offset) {
  const batch = extendedBatch(name);
  const original = await instantiate(name, paths.original);
  const expected = Array.from({ length: batch }, (_, i) => original.run(i));
  const variants = [];
  // For three tools the six children cover all compilation orders.
  const order = rotate(tools, offset);
  if (balanced && offset % 2) order.reverse();
  for (const tool of order) {
    const { run } = await instantiate(name, paths[tool]);
    variants.push({ tool, run, samples: [] });
  }
  for (let round = 0; round < hotBatches * 2; round++) {
    // Reverse each full rotation to balance the preceding tool as well.
    const rows = rotate(variants, round);
    if (balanced && Math.floor(round / variants.length) % 2) rows.reverse();
    for (const row of rows) {
      const results = new Array(batch);
      const start = performance.now();
      for (let i = 0; i < batch; i++) results[i] = row.run(i);
      const elapsed = performance.now() - start;
      assert.deepEqual(results, expected, name + " " + row.tool);
      if (round >= hotBatches) row.samples.push(elapsed);
    }
  }
  return Object.fromEntries(variants.map(r => [r.tool, r.samples]));
}

function extendedBatch(name) {
  return name === "kernel-wasmgc" ? 128 : name === "moonflac" ? 512 : cases[name][1];
}

function extendedGroup(name, inputs, folder) {
  const [file, , pin] = cases[name];
  const batch = extendedBatch(name);
  const original = join(pin ? inputs : join(here, "fixtures"), file);
  assert.equal(digest(readFileSync(original)), pin ?? kernels[file], file);
  const paths = { original }, variants = {};
  for (const tool of tools) {
    const dest = paths[tool] = join(folder, name + tool + ".wasm");
    if (tool === "v133") execFileSync("wasm-opt", [hotPreset, ...flags, original, "-o", dest]);
    else execFileSync(tool === "baseline" ? baseline : cli, ["opt", original, hotPreset, "--out", dest]);
    const bytes = readFileSync(dest);
    variants[tool] = { bytes: bytes.length, sha256: digest(bytes), samples: [] };
  }
  for (let n = 0; n < 6; n++) {
    const samples = JSON.parse(execFileSync(process.execPath,
      [self, "--hot-child", name, JSON.stringify(paths), String(n)]));
    for (const tool of tools) variants[tool].samples.push(samples[tool]);
  }
  for (const row of Object.values(variants)) row.hot_ms = median(row.samples.map(median));
  console.error(name, tools.map(t => [t, variants[t].bytes, variants[t].hot_ms.toFixed(4)]));
  return { name, file, batch, sha256: pin ?? kernels[file], variants };
}

if (process.argv[2] === "--hot-child") {
  console.log(JSON.stringify(await extendedHot(process.argv[3], JSON.parse(process.argv[4]), +process.argv[5])));
} else if (process.argv[2] === "--cold") {
  const { cold, run } = await instantiate(process.argv[3], process.argv[4]);
  console.log(JSON.stringify({ cold, result: run(0) }));
} else {
  const binaryen = execFileSync("wasm-opt", ["--version"], { encoding: "utf8" }).trim();
  assert.match(binaryen, /^wasm-opt version 133\b/);
  const hotOnly = process.argv[2] === "--extended";
  const inputs = resolve(process.argv[hotOnly ? 3 : 2] ?? join(here, "out/w11-external"));
  const folder = mkdtempSync(join(tmpdir(), "moon-runtime-"));
  const results = [];
  try {
    if (hotOnly) {
      assert.ok(presets.includes(hotPreset));
      for (const name of extended) results.push(extendedGroup(name, inputs, folder));
    } else {
      const names = process.argv.length > 3 ? process.argv.slice(3) : defaults;
      for (const name of names) {
        assert.ok(Object.hasOwn(cases, name), name);
        const group = await measure(name, folder, inputs);
        results.push(group);
        console.error("PASS", name, group.rows.map(r => r.hot_ms.toFixed(3)).join(" "));
      }
    }
    console.log(JSON.stringify({ node: process.version, v8: process.versions.v8, cpu: cpus()[0].model,
      platform: process.platform, binaryen, flags, cli_sha256: digest(readFileSync(cli)),
      baseline_sha256: baseline ? digest(readFileSync(baseline)) : undefined,
      preset: hotOnly ? hotPreset : undefined,
      warmups: hotOnly ? { processes: 6, hot: hotBatches, timed: hotBatches, balanced } : { optimizer: 1, cold: 1, hot: 7 }, results }, null, 2));
  } finally {
    rmSync(folder, { recursive: true, force: true });
  }
}
