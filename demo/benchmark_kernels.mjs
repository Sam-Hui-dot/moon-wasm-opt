// Compare execution of the pinned kernels, excluding CLI, compilation and instantiation.
// Usage: node demo/benchmark_kernels.mjs BASELINE_CLI CURRENT_CLI
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { performance } from "node:perf_hooks";

const tools = process.argv.slice(2);
assert.equal(tools.length, 2, "expected baseline and current CLI paths");
const folder = mkdtempSync(join(tmpdir(), "moon-kernels-"));
const names = ["original", "baseline", "current"];
const orders = [[0, 1, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0], [0, 2, 1], [1, 0, 2]];

function median(values) {
  const sorted = values.toSorted((a, b) => a - b);
  const i = sorted.length / 2;
  return (sorted[i - 1] + sorted[i]) / 2;
}

function measure(target, kernel) {
  const source = fileURLToPath(new URL("./fixtures/moonbit-kernel-" + target + ".wasm", import.meta.url));
  const files = [source];
  for (const [i, cli] of tools.entries()) {
    const output = join(folder, names[i + 1] + ".wasm");
    execFileSync(cli, ["opt", source, "-O2", "--out", output]);
    files.push(output);
  }
  const functions = files.map(file => {
    const module = new WebAssembly.Module(readFileSync(file));
    return new WebAssembly.Instance(module).exports[kernel];
  });
  const calls = 1024;
  const inputs = Array.from({ length: 32 }, (_, i) => 4096 + i);
  const expected = inputs.map(n => functions[0](n));
  const samples = functions.map(() => []);
  const results = new Int32Array(calls);
  for (let round = 0; round < 24; ++round) {
    for (const i of orders[round % orders.length]) {
      const run = functions[i];
      const start = performance.now();
      for (let k = 0; k < calls; ++k) results[k] = run(inputs[k & 31]);
      const elapsed = performance.now() - start;
      for (let k = 0; k < calls; ++k) assert.equal(results[k], expected[k & 31]);
      if (round >= 6) samples[i].push(elapsed);
    }
  }
  return { target, kernel, calls, inputs, warmups: 6, measured: 18,
    ms: Object.fromEntries(names.map((name, i) => [name, {
      median: median(samples[i]), samples: samples[i],
    }])) };
}

try {
  const results = [measure("wasm", "sum_weighted"), measure("wasmgc", "gc_point_score")];
  console.log(JSON.stringify({ node: process.version, v8: process.versions.v8, orders, results }, null, 2));
} finally {
  rmSync(folder, { recursive: true, force: true });
}
