// Run with a local Playwright package and Microsoft Edge or Google Chrome.
const assert = require("node:assert/strict");
const { once } = require("node:events");
const { mkdir, readFile } = require("node:fs/promises");
const { createServer } = require("node:http");
const { resolve } = require("node:path");
const playwrightPaths = [__dirname, resolve(__dirname, "out/playwright")];
const { chromium } = require(require.resolve("playwright", { paths: playwrightPaths }));
const playwrightVersion = require(require.resolve("playwright/package.json", { paths: playwrightPaths })).version;

const viewport = { width: 1280, height: 800 };
const docs = resolve(__dirname, "../docs");
const assets = {
  "/": ["index.html", "text/html"],
  "/moon-wasm-opt.js": ["moon-wasm-opt.js", "text/javascript"],
  "/samples.js": ["samples.js", "text/javascript"],
  "/run-worker.js": ["run-worker.js", "text/javascript"],
};

function serve() {
  return createServer(async (request, response) => {
    const entry = Object.hasOwn(assets, request.url) && assets[request.url];
    if (!entry) {
      response.writeHead(404).end();
      return;
    }
    const [file, contentType] = entry;
    try {
      const body = await readFile(resolve(docs, file));
      response.writeHead(200, { "Content-Type": contentType + "; charset=utf-8" });
      response.end(body);
    } catch (error) {
      response.writeHead(500).end(String(error));
    }
  });
}

async function stat(page, name) {
  return (await page.locator(".stat").filter({
    has: page.getByText(name, { exact: true }),
  }).locator(".v").textContent()).trim();
}

async function inspectOutput(page, file, format) {
  await page.locator("#status").filter({ hasText: "Optimized " + file }).waitFor();
  assert.equal(await page.locator("#fmt-badge").textContent(), "Format: " + format);
  assert.match(await page.locator("#moon-input").textContent(), /MoonBit static validation PASS$/);
  assert.match(await page.locator("#browser-input").textContent(), /WebAssembly\.validate\(\) PASS$/);
  assert.equal(await page.locator("#preset").inputValue(), "Oz");
  for (const name of ["MoonBit static validation", "Browser WebAssembly.validate()"]) {
    assert.equal(await stat(page, name), "VALID");
  }
  const sizes = [];
  for (const name of ["Original Size", "Optimized Size"]) {
    const value = await stat(page, name);
    assert.match(value, /^[\d,]+ B$/);
    sizes.push(Number(value.replace(/[^\d]/g, "")));
  }
  const [before, after] = sizes;
  assert.ok(after > 0 && after < before);
  const saved = (await page.locator(".stat").filter({ hasText: /Saved \(\d+ rounds\)/ })
    .locator(".v").textContent()).trim();
  assert.match(saved, /^-[\d,]+ B \([\d.]+%\)$/);
  assert.equal(Number(saved.split(" B")[0].replace(/,/g, "")), after - before);
  return { before, after };
}

async function inspectCharts(page, capture) {
  await page.getByRole("button", { name: "Pass Waterfall" }).click();
  const waterfall = page.locator("#wf-box svg");
  await waterfall.locator("rect").first().waitFor();
  assert.ok(Number(await waterfall.getAttribute("data-saved")) > 0);
  assert.match(await waterfall.textContent(), /Original Binary[\s\S]*Optimized Binary/);
  if (capture) {
    await capture("Pass Waterfall", "Start at the original size and follow the savings pass by pass.", "#wf-box", "start");
    await capture("Pass Waterfall totals", "Follow the later passes down to the optimized size.", "#wf-box", "end");
  }

  await page.getByRole("button", { name: "Size Treemap" }).click();
  await page.locator("#tm-box svg .tm-tile").first().waitFor();
  await page.getByRole("button", { name: "View: After Optimization" }).click();
  assert.match(await page.locator("#tm-box svg").textContent(), /Before Optimization/);
  await page.getByRole("button", { name: "View: Before Optimization" }).click();
  assert.match(await page.locator("#tm-box svg").textContent(), /After Optimization/);
  if (capture) await capture("Size Treemap", "Compare how much space each function occupies.", "#tm-box");
}

async function inspectComponent(page) {
  await page.locator("#component-card").waitFor({ state: "visible" });
  assert.equal(await page.locator("#fmt-badge").textContent(), "Format: Component Model");
  assert.equal(await page.locator("#output-card").isVisible(), false);
  assert.equal(await page.locator("#validation").isVisible(), false);
  assert.equal(await page.locator("#component-totals").textContent(),
    "204 B · 1 core modules (94 B, 1 valid) · 1 nested components");
  assert.match(await page.locator("#component-wit").textContent(), /export compute: func\(x: s32\) -> s32;/);
  const result = await page.locator("#component-result").textContent();
  assert.match(result, /^Component at 0: 204 B -> 153 B, 1 optimized, 0 skipped, 1 nested$/m);
  assert.match(result, /^Component at 11: 158 B -> 108 B, 1 optimized, 0 skipped, 0 nested$/m);
  assert.match(result, /^  WasmGC #0 at 21: 94 B -> 44 B$/m);
  return { before: 204, after: 153, core_before: 94, core_after: 44 };
}

async function checkComponentDownload(page, url) {
  const [download] = await Promise.all([
    page.waitForEvent("download"), page.getByRole("button", { name: "Download Optimized .wasm" }).click(),
  ]);
  assert.equal(download.suggestedFilename(), "nested-gc.component.opt.wasm");
  assert.ok(download.url().startsWith("blob:" + url));
  const bytes = await readFile(await download.path());
  assert.equal(bytes.length, 153);
  assert.equal(bytes.subarray(0, 8).toString("hex"), "0061736d0d000100");
  const inspected = await page.evaluate(b64 => ({
    validation: globalThis.MoonWasmOpt.validateWasm(b64),
    component: globalThis.MoonWasmOpt.inspectWasm(b64),
  }), bytes.toString("base64"));
  assert.equal(inspected.validation.ok, true);
  assert.equal(inspected.component.report.total_bytes, bytes.length);
  assert.equal(inspected.component.report.children[0].core_modules[0].bytes, 44);
  assert.equal(inspected.component.wit, await page.locator("#component-wit").textContent());
}

async function main() {
  const args = process.argv.slice(2);
  assert.ok(args.length === 0 || (args.length === 2 && args[0] === "--frames"),
    "Usage: node demo/playground_browser.js [--frames DIRECTORY]");
  const frameDir = args.length ? resolve(args[1]) : null;
  const frames = [];
  const tests = [];
  if (frameDir) await mkdir(frameDir, { recursive: true });
  const channel = process.env.PLAYGROUND_BROWSER || "msedge";
  assert.ok(["msedge", "chrome"].includes(channel), "Use msedge or chrome");
  const server = serve();
  const missingAssets = [];
  server.on("request", request => {
    if (!Object.hasOwn(assets, request.url)) missingAssets.push(request.url);
  });
  server.listen(0, "127.0.0.1");
  let browser;
  try {
    await once(server, "listening");
    browser = await chromium.launch({ channel, headless: true });
    const context = await browser.newContext({ locale: "en-US", viewport, deviceScaleFactor: 1 });
    const url = `http://127.0.0.1:${server.address().port}/`;
    const issues = { console_errors: [], console_warnings: [], page_errors: [], request_failed: [], non_200: [] };
    context.on("response", response => {
      if (response.status() !== 200) issues.non_200.push(`${response.status()} ${response.url()}`);
    });
    context.on("requestfailed", request => {
      issues.request_failed.push(`${request.failure()?.errorText} ${request.url()}`);
    });
    context.on("console", message => {
      if (message.type() === "error") issues.console_errors.push(message.text());
      if (message.type() === "warning") issues.console_warnings.push(message.text());
    });
    await context.route("http*://**/*", route =>
      route.request().url().startsWith(url) ? route.continue() : route.abort());
    const page = await context.newPage();
    page.on("pageerror", error => issues.page_errors.push(error.message));

    async function capture(title, summary, focus, block = "center") {
      if (!frameDir) return;
      if (focus) {
        await page.locator(focus).evaluate((el, block) => el.scrollIntoView({ block }), block);
      } else {
        await page.evaluate(() => window.scrollTo(0, 0));
      }
      const file = `frame-${frames.length + 1}.png`;
      await page.screenshot({ path: resolve(frameDir, file), animations: "disabled", caret: "hide" });
      frames.push({ file, title, summary });
    }

    const response = await page.goto(url);
    assert.equal(response.status(), 200);

    const samples = [
      [null, "moonbit-self-cli-wasm.wasm", "Linear Wasm 2.0"],
      ["#demo-self-gc", "moonbit-self-lib-wasmgc.wasm", "WasmGC"],
      ["#demo-kernel-wasm", "moonbit-kernel-wasm.wasm", "Linear Wasm 2.0"],
      ["#demo-kernel-gc", "moonbit-kernel-wasmgc.wasm", "WasmGC"],
    ];
    for (const [button, file, format] of samples) {
      if (button) await page.locator(button).click();
      const sizes = await inspectOutput(page, file, format);
      const gcKernel = button === "#demo-kernel-gc";
      if (gcKernel) {
        await page.getByRole("button", { name: "Optimize Now" }).click();
        await inspectOutput(page, file, format);
        await capture("Optimize a WasmGC sample",
          `-Oz saves ${sizes.before - sizes.after} bytes. Both input and output pass two validators.`);
      }
      await inspectCharts(page, gcKernel ? capture : null);
      tests.push({ name: file, format, preset: "-Oz", ...sizes, dual_validation: true,
        waterfall: true, treemap: true });
    }

    await page.locator('#tm-box .tm-tile[data-name$="fib"]').click();
    await page.locator("#tab-wat").waitFor();
    assert.match(await page.locator("#wat-query").inputValue(), /fib$/);
    await page.locator("#wat-query").fill("fib");
    await page.getByRole("button", { name: "Disassemble Before / After" }).click();
    for (const id of ["#wat-before", "#wat-after"]) {
      assert.match(await page.locator(id).textContent(), /^\(func\b/m);
    }
    tests.push({ name: "WAT disassembly", function: "fib", before: true, after: true, linked_from_treemap: true });
    await capture("WAT disassembly", "Inspect the fib function before and after optimization.", "#tab-wat");

    await page.locator("#wat-panel summary").click();
    const editor = page.getByRole("textbox", { name: "WebAssembly text source" });
    await editor.fill('(module (func (export "answer") (result i32) i32.const 40 i32.const 2 i32.add))');
    await inspectOutput(page, "editor.wasm", "Linear Wasm 2.0");
    assert.equal(await page.locator("#wat-status").textContent(), "Assembled and validated");
    await page.getByRole("button", { name: "Assemble and Optimize" }).click();
    await inspectOutput(page, "editor.wasm", "Linear Wasm 2.0");
    await page.getByRole("button", { name: "Edit Optimized WAT" }).click();
    assert.match(await editor.inputValue(), /i32\.const 42/);
    await capture("Assemble and optimize WAT", "Edit the source and see 40 + 2 fold to i32.const 42.", "#wat-panel");

    await page.locator("#execute-panel summary").click();
    await page.locator("#execute-func").fill("answer");
    await page.locator("#execute-args").fill("[]");
    for (const [engine, module, expected] of [
      ["moonbit", "input", {ok: true, results: [{type: "i32", value: "42"}]}],
      ["native", "optimized", {ok: true, results: [42]}],
    ]) {
      await page.locator("#execute-engine").selectOption(engine);
      await page.locator("#execute-module").selectOption(module);
      await page.locator("#execute-btn").click();
      const result = page.locator("#execute-result").filter({hasText: /"ok":/});
      await result.waitFor();
      assert.deepEqual(JSON.parse(await result.textContent()), expected);
    }

    tests.push({ name: "Run export with both engines", moonbit_input: 42, native_optimized: 42 });
    const previousResult = await page.locator("#status").textContent();
    await editor.fill("(module\n  (func bad))");
    const error = page.locator("#wat-status.err");
    await error.waitFor();
    const watDiagnostic = await error.textContent();
    assert.match(watDiagnostic, /^Line 2, column [1-9]\d* · /);
    assert.equal(await page.locator("#status").textContent(), previousResult);

    tests.push({ name: "WAT assembly and re-edit", live_optimization: true, diagnostic: watDiagnostic });
    await page.locator("#wat-panel summary").click();
    await page.locator("#execute-panel summary").click();

    await page.locator("#demo-component").click();
    const componentSizes = await inspectComponent(page);
    await page.getByRole("button", { name: "Optimize Now" }).click();
    await inspectComponent(page);
    assert.match(await page.locator("#status").textContent(), /nested-gc\.component\.wasm.*Saved 51 B\./);
    await capture("Optimize a nested Component", "204 B to 153 B. The embedded WasmGC module drops from 94 B to 44 B.");
    await page.locator("#component-card summary").click();
    await page.locator("#component-bill").waitFor();
    assert.match(await page.locator("#component-bill").textContent(), /Core module #0 at byte 21, 94 B, 3 functions, valid/);
    if (frameDir) await page.locator("#component-bill").evaluate(el => { el.scrollTop = el.scrollHeight; });
    await capture("Inspect Component boundaries", "Review the WIT interface, module offsets and enclosing sections.", "#component-card", "start");
    await checkComponentDownload(page, url);
    tests.push({ name: "Nested Component Model sample", preset: "-Oz", ...componentSizes,
      wit: "compute", nested_components: 1, download_valid: true });

    // Encoded by wasm-tools parse: one core module and a canonical lift of answer.
    const component = Buffer.from(
      "0061736d0d00010001270061736d010000000105016000017f03020100070a0106616e7377657200000a06010400412a0b" +
      "020401000000060c010000010006616e737765720705014000007908060100000000000b0c010006616e73776572010000",
      "hex",
    );
    const upload = page.locator("#file-input");
    await upload.setInputFiles({ name: "answer.component.wasm", mimeType: "application/wasm", buffer: component });
    await page.locator("#component-card").waitFor({ state: "visible" });
    assert.equal(await page.locator("#fmt-badge").textContent(), "Format: Component Model");
    assert.match(await page.locator("#component-totals").textContent(), /1 core modules \(39 B, 1 valid\)/);
    assert.match(await page.locator("#component-wit").textContent(), /export answer: func\(\) -> u32;/);
    await upload.setInputFiles({
      name: "truncated.component.wasm", mimeType: "application/wasm", buffer: component.subarray(0, -1),
    });
    const componentError = page.locator("#input-diagnostic");
    await componentError.waitFor({ state: "visible" });
    assert.match(await componentError.textContent(), /component export at byte \d+.*exceeds/);
    await page.locator("#demo-kernel-wasm").click();
    await inspectOutput(page, "moonbit-kernel-wasm.wasm", "Linear Wasm 2.0");
    tests.push({ name: "Component Model upload and recovery", core_bytes: 39, wit: "answer",
      truncated_diagnostic: true, recovered: true });

    await page.waitForLoadState("networkidle");
    assert.deepEqual(missingAssets, []);
    for (const [name, entries] of Object.entries(issues)) assert.deepEqual(entries, [], name);
    console.log(JSON.stringify({
      browser: channel,
      version: browser.version(),
      playwright: playwrightVersion,
      headless: true,
      viewport,
      tests,
      ...Object.fromEntries(Object.entries(issues).map(([name, entries]) => [name, entries.length])),
      ...(frameDir ? { frames } : {}),
    }, null, 2));
  } finally {
    try {
      if (browser) await browser.close();
    } finally {
      await new Promise((done, fail) => server.close(error => error ? fail(error) : done()));
    }
  }
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
