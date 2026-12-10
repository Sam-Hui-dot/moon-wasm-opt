// Run with a local Playwright package and Microsoft Edge or Google Chrome.
const assert = require("node:assert/strict");
const { once } = require("node:events");
const { readFile } = require("node:fs/promises");
const { createServer } = require("node:http");
const { resolve } = require("node:path");
const { chromium } = require("playwright");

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

async function inspectOutput(page, file, format) {
  await page.locator("#status").filter({ hasText: "Optimized " + file }).waitFor();
  assert.equal(await page.locator("#fmt-badge").textContent(), "Format: " + format);
  assert.match(await page.locator("#moon-input").textContent(), /MoonBit static validation PASS$/);
  assert.match(await page.locator("#browser-input").textContent(), /WebAssembly\.validate\(\) PASS$/);
  for (const name of ["MoonBit static validation", "Browser WebAssembly.validate()"]) {
    const card = page.locator(".stat").filter({ has: page.getByText(name, { exact: true }) });
    assert.equal(await card.locator(".v").textContent(), "VALID");
  }
  for (const name of ["Original Size", "Optimized Size"]) {
    const card = page.locator(".stat").filter({ has: page.getByText(name, { exact: true }) });
    assert.match(await card.locator(".v").textContent(), /^[\d,]+ B$/);
  }
  const savings = page.locator(".stat").filter({ hasText: /Saved \(\d+ rounds\)/ });
  assert.match(await savings.locator(".v").textContent(), /^-[\d,]+ B \([\d.]+%\)$/);
  await page.locator("#wf-box svg rect").first().waitFor();
  await page.getByRole("button", { name: "Size Treemap" }).click();
  await page.locator("#tm-box svg .tm-tile").first().waitFor();
  await page.getByRole("button", { name: "Pass Waterfall" }).click();
}

async function main() {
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
    const page = await browser.newPage({ locale: "en-US" });
    const issues = { errors: [], warnings: [], pageErrors: [] };
    const failedResponses = [];
    page.on("response", response => {
      if (response.status() >= 400) failedResponses.push(`${response.status()} ${response.url()}`);
    });
    page.on("console", message => {
      if (message.type() === "error") issues.errors.push(message.text());
      if (message.type() === "warning") issues.warnings.push(message.text());
    });
    page.on("pageerror", error => issues.pageErrors.push(error.message));
    const response = await page.goto(`http://127.0.0.1:${server.address().port}/`);
    assert.ok(response.ok());

    const samples = [
      [null, "moonbit-self-cli-wasm.wasm", "Linear Wasm 2.0"],
      ["#demo-self-gc", "moonbit-self-lib-wasmgc.wasm", "WasmGC"],
      ["#demo-kernel-wasm", "moonbit-kernel-wasm.wasm", "Linear Wasm 2.0"],
      ["#demo-kernel-gc", "moonbit-kernel-wasmgc.wasm", "WasmGC"],
    ];
    for (const [button, file, format] of samples) {
      if (button) await page.locator(button).click();
      await inspectOutput(page, file, format);
    }

    await page.locator("#wat-panel summary").click();
    const editor = page.getByRole("textbox", { name: "WebAssembly text source" });
    await editor.fill('(module (func (export "answer") (result i32) i32.const 40 i32.const 2 i32.add))');
    await inspectOutput(page, "editor.wasm", "Linear Wasm 2.0");
    assert.equal(await page.locator("#wat-status").textContent(), "Assembled and validated");
    await page.getByRole("button", { name: "Edit Optimized WAT" }).click();
    assert.match(await editor.inputValue(), /i32\.const 42/);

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

    const previousResult = await page.locator("#status").textContent();
    await editor.fill("(module\n  (func bad))");
    const error = page.locator("#wat-status.err");
    await error.waitFor();
    const watDiagnostic = await error.textContent();
    assert.match(watDiagnostic, /^Line 2, column [1-9]\d* · /);
    assert.equal(await page.locator("#status").textContent(), previousResult);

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

    assert.deepEqual(failedResponses, []);
    assert.deepEqual(missingAssets, []);
    assert.deepEqual(issues, { errors: [], warnings: [], pageErrors: [] });
    console.log(JSON.stringify({
      browser: channel,
      version: browser.version(),
      playwright: require("playwright/package.json").version,
      samples: samples.map(([, file]) => file),
      wat: { liveOptimization: true, diagnostic: watDiagnostic },
      execution: { moonbitInput: 42, nativeOptimized: 42 },
      component: { upload: true, coreBytes: 39, wit: "answer", truncatedDiagnostic: true },
      consoleErrors: issues.errors.length,
      consoleWarnings: issues.warnings.length,
      pageErrors: issues.pageErrors.length,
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
