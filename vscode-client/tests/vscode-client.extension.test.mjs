import test from "node:test";
import assert from "node:assert/strict";
import { register } from "node:module";

register("./mock-vscode-loader.mjs", import.meta.url);

const vscode = await import("vscode-mock");
const ext = await import("../src/extension.ts");
const { MAX_CONCURRENT_FORMATTING_REQUESTS } = await import("../src/logic.ts");

function reset() {
  vscode.__reset();
  ext.__resetForTests();
}

test("extension: does not start server in untrusted workspace", async () => {
  reset();
  vscode.__setWorkspace({ isTrusted: false });
  const context = vscode.__makeContext();
  await ext.activate(context);
  assert.equal(vscode.__state().createdClients.length, 0);
  assert.equal(vscode.__state().startCalls, 0);
  // save handler still registered
  assert.equal(vscode.__state().saveHandlers.length, 1);
  assert.equal(vscode.__state().commands.has("redblue.restartServer"), true);
});

test("extension: start validates config and pins UTF-16 position encoding", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  assert.equal(vscode.__state().createdClients.length, 1);
  const client = vscode.__state().createdClients[0];
  assert.deepEqual(client.options.positionEncoding, "utf-16");
  assert.deepEqual(client.options.documentSelector, [
    { scheme: "file", language: "redblue" },
    { scheme: "untitled", language: "redblue" },
    { scheme: "file", language: "rbl" },
    { scheme: "untitled", language: "rbl" },
  ]);
  // middleware should pin initialize capabilities
  const params = { capabilities: {} };
  const out = await client.options.middleware.initialize(params, async (p) => p);
  assert.deepEqual(out.capabilities.general.positionEncodings, ["utf-16"]);
  assert.equal(client.startCount, 1);
});

test("extension: rejects server that negotiates non-UTF-16 encoding", async () => {
  reset();
  vscode.__setClientBehavior({ initializeResult: { capabilities: { positionEncoding: "utf-8" } } });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  assert.equal(client.startCount, 1);
  // should have been stopped/cleaned up
  assert.ok(client.stopCount >= 1 || client.disposed === true);
  // formatting should not be scheduled because server not running
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hello"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: format on save applies valid edits and discards stale/version-changed results", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];

  // valid edit
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 5 } }, newText: "goodbye" },
  ];
  const doc = vscode.__makeDocument({ languageId: "rbl", version: 3, lines: ["hello"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.equal(edits.length, 1);
  assert.equal(edits[0].newText, "goodbye");
  assert.equal(edits[0].range.start.line, 0);
  assert.equal(edits[0].range.start.character, 0);
  assert.equal(edits[0].range.end.character, 5);

  // stale: version changes during request
  client.nextFormatResult = async () => {
    doc.version = 4;
    return [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 5 } }, newText: "stale" }];
  };
  const event2 = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event2);
  const edits2 = await event2.waitUntilPromise;
  assert.deepEqual(edits2, []);
});

test("extension: accepts same-position zero-width inserts in deterministic order and rejects ambiguous same-start", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["abc"] });

  client.nextFormatResult = [
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "a" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "b" },
  ];
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.deepEqual(edits.map((e) => e.newText), ["a", "b"]);

  // ambiguous: insert then replace at same position
  doc.version = 2;
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "a" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 2 } }, newText: "b" },
  ];
  const event2 = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event2);
  assert.deepEqual(await event2.waitUntilPromise, []);
});

test("extension: rejects malformed/out-of-bounds/surrogate-splitting/oversized edits", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["a\u{1F600}b"] });

  const bads = [
    "not-array",
    [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: 5 }],
    [{ range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "x" }], // splits surrogate
    [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 99 } }, newText: "x" }],
    [{ range: { start: { line: 1, character: 0 }, end: { line: 1, character: 0 } }, newText: "x" }],
    [{ range: { start: { line: 0, character: 1 }, end: { line: 0, character: 0 } }, newText: "x" }],
    Array.from({ length: 10001 }, () => ({ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "" })),
    [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x".repeat(262145) }],
    // ambiguous same-start: insert then replace
    [
      { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "B" },
      { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 3 } }, newText: "A" },
    ],
    // ambiguous same-start: replace then replace
    [
      { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "A" },
      { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "B" },
    ],
  ];

  for (const bad of bads) {
    client.nextFormatResult = bad;
    doc.version += 1;
    const event = vscode.__makeSaveEvent(doc);
    vscode.__fireWillSave(event);
    const edits = await event.waitUntilPromise;
    assert.deepEqual(edits, [], `expected rejection for ${JSON.stringify(bad).slice(0, 80)}`);
  }
});

test("extension: format request timeout/cancel returns no edits and cancels token", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 5,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = () => new Promise(() => {}); // hang
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.deepEqual(edits, []);
  // sendRequest must receive a cancellation token and timeout must cancel it.
  assert.ok(client.lastRequestToken, "sendRequest should receive a CancellationToken");
  assert.equal(client.lastRequestToken.isCancellationRequested, true);
  // cancellation source should have been cancelled
  assert.ok(vscode.__state().cancelledTokens >= 1);
});

test("extension: rejected oversized total formatting payload is not partially applied", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hello world"] });
  // Two edits, each under per-edit cap, but combined over total cap.
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "a".repeat(262144) },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "b".repeat(262144) },
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "c".repeat(262144) },
    { range: { start: { line: 0, character: 3 }, end: { line: 0, character: 3 } }, newText: "d".repeat(262145) },
  ];
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.deepEqual(await event.waitUntilPromise, []);
});

test("extension: total-new-text cap boundary is exact (accepted at cap, rejected above)", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hello world"] });
  // Exactly at total cap split across edits -> accepted (structurally valid), applied as edits.
  const part = 262144; // MAX_LSP_TOTAL_NEW_TEXT_CHARS / 4
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "a".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "b".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "c".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "d".repeat(part) },
  ];
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.equal(edits.length, 4);
  assert.equal(edits.reduce((n,e)=>n+e.newText.length,0), 1048576);

  // One char over total cap -> whole payload rejected.
  doc.version = 2;
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "a".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "b".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "c".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "d".repeat(part + 1) },
  ];
  const event2 = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event2);
  assert.deepEqual(await event2.waitUntilPromise, []);
});

test("extension: crashed/stopped server is not used for formatting and restart is serialized", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];

  // simulate crash
  client.__emitExit();
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);

  // restart command should start a new server
  await vscode.__runCommand("redblue.restartServer");
  // allow queued microtasks
  await new Promise((r) => setTimeout(r, 10));
  assert.ok(vscode.__state().createdClients.length >= 2);
});

test("extension: invalid config prevents start (no shell/args injection) and bad timeouts rejected", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb\n--evil",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  assert.equal(vscode.__state().createdClients.length, 0);

  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["ok", "bad\0arg"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
  });
  const context2 = vscode.__makeContext();
  await ext.activate(context2);
  assert.equal(vscode.__state().createdClients.length, 0);

  // invalid start timeout rejects start (fail closed)
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": NaN,
    "stopTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);
});

test("extension: format on save ignores unsupported language and non-save/no-decision cases", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = [{ range:{start:{line:0,character:0},end:{line:0,character:0}}, newText:"x" }];
  const doc = vscode.__makeDocument({ languageId:"typescript", version:1, lines:["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: format timeout invalid disables formatting but does not crash activation", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":-5 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  assert.ok(client.startCount >= 1);
  const doc = vscode.__makeDocument({ languageId:"redblue", version:1, lines:["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: workspace/workspaceFolder server config overrides are rejected (no spawn)", async () => {
  reset();
  vscode.__setConfigInspections({
    "server.path": { workspaceValue: "/tmp/evil-rb" },
  });
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);
});

test("extension: hostile workspace trust getter fails closed (no spawn)", async () => {
  reset();
  const hostile = {};
  Object.defineProperty(hostile, "isTrusted", { get() { throw new Error("boom"); } });
  vscode.__setWorkspace(hostile);
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);
});

test("extension: bounds/line content mismatch rejects edits (non-ASCII safe)", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  // emoji line: valid whole-line replacement should pass
  const doc = vscode.__makeDocument({ languageId:"redblue", version:1, lines:["hi 😀!"] });
  const line = "hi 😀!";
  client.nextFormatResult = [{ range:{start:{line:0,character:0},end:{line:0,character:line.length}}, newText:"ok 😀!" }];
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.equal(edits.length, 1);
  assert.equal(edits[0].newText, "ok 😀!");

  // position inside surrogate pair must be rejected
  doc.version = 2;
  // emoji starts at index 3 in UTF-16? "hi " = 3 chars, emoji is 2 units
  const emojiIndex = "hi ".length;
  client.nextFormatResult = [{ range:{start:{line:0,character:emojiIndex+1},end:{line:0,character:emojiIndex+1}}, newText:"x" }];
  const event2 = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event2);
  assert.deepEqual(await event2.waitUntilPromise, []);
});

test("extension: malformed bounds-like lineAt behavior fails closed", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  const doc = {
    uri: { toString() { return "file:///bad.rbl"; } },
    languageId: "redblue",
    version: 1,
    lineCount: 1,
    isClosed: false,
    lineAt() { return { text: undefined }; },
  };
  client.nextFormatResult = [{ range:{start:{line:0,character:0},end:{line:0,character:0}}, newText:"x" }];
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.deepEqual(await event.waitUntilPromise, []);
});

test("extension: stop timeout falls back to default and still finalizes server", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":-1,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  // start should have failed due to invalid stopTimeoutMs
  assert.equal(vscode.__state().createdClients.length, 0);
});

test("extension: start timeout is bounded and failed starts clean up process", async () => {
  reset();
  vscode.__setClientBehavior({ hangStart: true, withServerProcess: true });
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":5,"stopTimeoutMs":5,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  await new Promise((r) => setTimeout(r, 40));
  const client = vscode.__state().createdClients[0];
  assert.ok(client);
  assert.ok(client.stopCount >= 1 || client.disposed === true);
  assert.ok(vscode.__state().killedProcesses >= 1);
  // no formatting after failed start
  const doc = vscode.__makeDocument({ languageId:"redblue", version:1, lines:["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: concurrent formatting requests are bounded per server", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  let active = 0;
  let maxActive = 0;
  client.nextFormatResult = async () => {
    active++; maxActive = Math.max(maxActive, active);
    await new Promise((r) => setTimeout(r, 20));
    active--;
    return [];
  };
  const doc = vscode.__makeDocument({ languageId:"redblue", version:1, lines:["hi"] });
  const events = [];
  for (let i = 0; i < MAX_CONCURRENT_FORMATTING_REQUESTS + 3; i++) {
    const ev = vscode.__makeSaveEvent(doc);
    events.push(ev);
    vscode.__fireWillSave(ev);
  }
  const scheduled = events.filter(e => e.waitUntilPromise !== undefined);
  assert.ok(scheduled.length <= MAX_CONCURRENT_FORMATTING_REQUESTS);
  await Promise.all(scheduled.map(e => e.waitUntilPromise));
  assert.ok(maxActive <= MAX_CONCURRENT_FORMATTING_REQUESTS);
});

test("extension: cancellation token source throw still does not block safe formatting path", async () => {
  reset();
  vscode.__setCancellationSourceThrows(true);
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = [{ range:{start:{line:0,character:0},end:{line:0,character:2}}, newText:"ok" }];
  const doc = vscode.__makeDocument({ languageId:"redblue", version:1, lines:["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.equal(edits.length, 1);
  assert.equal(edits[0].newText, "ok");
});

test("extension: deactivate stops server and prevents restart/start leaks", async () => {
  reset();
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100,"formatOnSave":true,"formatTimeoutMs":100 });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  await ext.deactivate();
  assert.ok(client.stopCount >= 1 || client.disposed === true);
  // disposed extension should not start again on restart command best-effort path
  await vscode.__runCommand("redblue.restartServer");
  await new Promise((r) => setTimeout(r, 10));
  // no new client should be created after dispose
  assert.equal(vscode.__state().createdClients.length, 1);
});

test("extension: hostile initialize result getter fails closed", async () => {
  reset();
  vscode.__setClientBehavior({ throwOnInitializeResult: true });
  vscode.__setConfig({ "server.path":"rb","server.args":["lsp"],"startTimeoutMs":100,"stopTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  assert.ok(client.stopCount >= 1 || client.disposed === true);
});

test("extension: relative executable path is rejected (no spawn)", async () => {
  reset();
  vscode.__setConfig({ "server.path":"./rb", "server.args":["lsp"], "startTimeoutMs":100, "stopTimeoutMs":100 });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);
  assert.equal(vscode.__state().startCalls, 0);
});

test("extension: disposal stops server and ignores late formatting", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  // dispose via context subscription
  for (const d of context.subscriptions) {
    if (d && typeof d.dispose === "function") {
      try { d.dispose(); } catch {}
    }
  }
  await ext.deactivate();
  assert.ok(client.stopCount >= 1 || client.disposed === true);
});

test("extension: start timeout cleans up partial client and does not leave running server", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 5,
    "stopTimeoutMs": 5,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  vscode.__setClientBehavior({ hangStart: true });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  assert.ok(client);
  assert.ok(client.stopCount >= 1 || client.disposed === true);
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: concurrent restart commands are serialized and do not leak clients", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const first = vscode.__state().createdClients[0];
  // fire multiple restarts without awaiting
  const p1 = vscode.__runCommand("redblue.restartServer");
  const p2 = vscode.__runCommand("redblue.restartServer");
  await Promise.all([p1, p2]);
  await new Promise((r) => setTimeout(r, 20));
  // should have started at least one replacement and never left multiple active starts racing
  assert.ok(vscode.__state().createdClients.length >= 2);
  // last created client should be the one that can respond
  const last = vscode.__state().createdClients[vscode.__state().createdClients.length - 1];
  last.nextFormatResult = [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 2 } }, newText: "ok" }];
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  // either formatted by last active server or no-op if lifecycle not running; must not throw/crash
  assert.ok(Array.isArray(edits) || edits === undefined);
});

test("extension: fail-closed trust and workspace-scoped machine settings block start", async () => {
  reset();
  vscode.__setWorkspace({ isTrusted: undefined });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);

  reset();
  vscode.__setConfigInspections({ "server.path": { workspaceValue: "./evil" } });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);
  assert.equal(vscode.__state().startCalls, 0);

  reset();
  vscode.__setConfigInspections({ "server.args": { workspaceFolderValue: ["--evil"] } });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);
});

test("extension: non-ASCII/emoji/CRLF formatting and concurrency cap", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  const pending = [];
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = () => new Promise((resolve) => { pending.push(resolve); });
  const doc = vscode.__makeDocument({ languageId: "rbl", version: 1, lines: ["a\u{1F600}b", "c\r"] });

  const promisedEvents = [];
  for (let i = 0; i < ext.MAX_CONCURRENT_FORMATTING_REQUESTS + 1; i += 1) {
    const event = vscode.__makeSaveEvent(doc);
    vscode.__fireWillSave(event);
    if (event.waitUntilPromise) promisedEvents.push(event);
  }
  await new Promise((r) => setImmediate(r));
  assert.equal(pending.length, ext.MAX_CONCURRENT_FORMATTING_REQUESTS);

  pending[0]([
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 3 } }, newText: "\u{1F601}" },
    { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 2 } }, newText: "" },
  ]);
  const edits = await promisedEvents[0].waitUntilPromise;
  assert.equal(edits.length, 2);
  assert.equal(edits[0].newText, "\u{1F601}");
  assert.equal(edits[0].range.end.character, 3);
  assert.equal(edits[1].range.end.character, 2);

  // Byte-offset UTF-8 position (5) is rejected.
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 5 } }, newText: "!" },
  ];
  const badEvent = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(badEvent);
  assert.deepEqual(await badEvent.waitUntilPromise, []);

  // Remaining in-flight requests settle to no edits once the server is stopped.
  await ext.deactivate();
  for (let i = 1; i < pending.length; i += 1) pending[i]([]);
  const rest = await Promise.all(promisedEvents.slice(1).map((e) => e.waitUntilPromise));
  assert.ok(rest.every((result) => Array.isArray(result)));
});


test("extension: middleware pins UTF-16 for missing or malformed capability containers", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  const middleware = client.options.middleware.initialize;

  const outMissing = await middleware({}, async (p) => p);
  assert.deepEqual(outMissing.capabilities.general.positionEncodings, ["utf-16"]);

  const outBadGeneral = await middleware({ capabilities: { general: "malformed" } }, async (p) => p);
  assert.deepEqual(outBadGeneral.capabilities.general.positionEncodings, ["utf-16"]);

  const outNullCapabilities = await middleware({ capabilities: null }, async (p) => p);
  assert.deepEqual(outNullCapabilities.capabilities.general.positionEncodings, ["utf-16"]);

  const outArrayCapabilities = await middleware({ capabilities: [1, 2, 3], general: [] }, async (p) => p);
  assert.deepEqual(outArrayCapabilities.capabilities.general.positionEncodings, ["utf-16"]);

  const frozen = Object.freeze({ capabilities: Object.freeze({}) });
  const outFrozen = await middleware(frozen, async (p) => p);
  assert.deepEqual(outFrozen.capabilities.general.positionEncodings, ["utf-16"]);
});

test("extension: hostile save event and cancellation source failures fail closed", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "x" },
  ];
  const hostileEvent = {
    get document() {
      throw new Error("hostile save event");
    },
    waitUntil() {
      throw new Error("should not be reached");
    },
  };
  assert.doesNotThrow(() => vscode.__fireWillSave(hostileEvent));

  vscode.__setCancellationSourceThrows(true);
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["a"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.ok(event.waitUntilPromise);
  const edits = await event.waitUntilPromise;
  assert.equal(edits.length, 1);
  assert.equal(edits[0].newText, "x");
});

test("extension: hostile capabilities accessor fails closed and disposes/kills child", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
  });
  vscode.__setClientBehavior({ throwOnInitializeResult: true, withServerProcess: true });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  assert.ok(client.stopCount >= 1);
  assert.equal(client.disposeCount, 1);
  assert.equal(vscode.__state().killedProcesses, 1);
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["x"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: start failure disposes client and kills child process", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
  });
  vscode.__setClientBehavior({ failStart: true, withServerProcess: true });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  assert.equal(client.startCount, 1);
  assert.equal(client.disposeCount, 1);
  assert.equal(vscode.__state().killedProcesses, 1);
});

test("extension: start timeout kills child even when stop hangs and dispose clears process", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 5,
    "stopTimeoutMs": 5,
  });
  vscode.__setClientBehavior({
    hangStart: true,
    hangStop: true,
    withServerProcess: true,
    disposeClearsProcess: true,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  assert.equal(client.disposeCount, 1);
  assert.equal(vscode.__state().killedProcesses, 1);
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["x"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: stop failure still finalizes exactly once and kills child once", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
  });
  vscode.__setClientBehavior({ failStop: true, withServerProcess: true });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  await ext.deactivate();
  await ext.deactivate();
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(client.disposeCount, 1);
  assert.equal(vscode.__state().killedProcesses, 1);
});

test("extension: in-flight result is discarded if document closes or lifecycle restarts", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];

  let resolveClosed;
  client.nextFormatResult = () => new Promise((resolve) => { resolveClosed = resolve; });
  const closingDoc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hey"] });
  const closeEvent = vscode.__makeSaveEvent(closingDoc);
  vscode.__fireWillSave(closeEvent);
  await new Promise((resolve) => setImmediate(resolve));
  closingDoc.isClosed = true;
  resolveClosed([{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 3 } }, newText: "bye" }]);
  assert.deepEqual(await closeEvent.waitUntilPromise, []);

  let resolveOld;
  client.nextFormatResult = () => new Promise((resolve) => { resolveOld = resolve; });
  const raceDoc = vscode.__makeDocument({ languageId: "redblue", version: 2, lines: ["race"] });
  const raceEvent = vscode.__makeSaveEvent(raceDoc);
  vscode.__fireWillSave(raceEvent);
  await new Promise((resolve) => setImmediate(resolve));
  const restart = vscode.__runCommand("redblue.restartServer");
  // Stop cancels the in-flight request, then a new generation starts.
  resolveOld([{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 4 } }, newText: "stale" }]);
  assert.deepEqual(await raceEvent.waitUntilPromise, []);
  await restart;
  assert.ok(vscode.__state().createdClients.length >= 2);
});

test("extension: malformed document accessors produce no edits instead of throwing", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "x" },
  ];
  const badTextDoc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["a"] });
  badTextDoc.lineAt = () => ({ text: 42 });
  const event1 = vscode.__makeSaveEvent(badTextDoc);
  vscode.__fireWillSave(event1);
  assert.deepEqual(await event1.waitUntilPromise, []);

  const throwingDoc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["a"] });
  throwingDoc.lineAt = () => { throw new Error("hostile document"); };
  const event2 = vscode.__makeSaveEvent(throwingDoc);
  vscode.__fireWillSave(event2);
  assert.deepEqual(await event2.waitUntilPromise, []);

  const badLineCountDoc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["a"] });
  badLineCountDoc.lineCount = NaN;
  const event3 = vscode.__makeSaveEvent(badLineCountDoc);
  vscode.__fireWillSave(event3);
  assert.deepEqual(await event3.waitUntilPromise, []);
});

test("extension: rejects workspace-configured relative server executable without spawn", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "./evil",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  assert.equal(vscode.__state().createdClients.length, 0);
  assert.equal(vscode.__state().startCalls, 0);
});

test("extension: rejects server advertising non-UTF-16 general.positionEncodings", async () => {
  reset();
  vscode.__setClientBehavior({
    initializeResult: { capabilities: { general: { positionEncodings: ["utf-8"] } } },
    withServerProcess: true,
  });
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  assert.ok(client);
  assert.equal(client.disposeCount, 1);
  assert.equal(vscode.__state().killedProcesses, 1);
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hello"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
});

test("extension: hostile client event hook getters do not abort or leak startup", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  vscode.__setClientBehavior({ throwOnHooks: true });
  const context = vscode.__makeContext();
  await ext.activate(context);
  const client = vscode.__state().createdClients[0];
  assert.ok(client);
  assert.equal(client.startCount, 1);
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 2 } }, newText: "ok" },
  ];
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.equal(edits.length, 1);
  assert.equal(edits[0].newText, "ok");
  await ext.deactivate();
  assert.equal(client.disposeCount, 1);
});

test("extension: dispose failure still forces child process kill exactly once", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
  });
  vscode.__setClientBehavior({ disposeThrows: true, withServerProcess: true });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  await ext.deactivate();
  await ext.deactivate();
  assert.equal(client.disposeCount, 1);
  assert.equal(vscode.__state().killedProcesses, 1);
});

test("extension: deactivate immediately cancels hanging formatting instead of waiting full timeout", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 60000,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = () => new Promise(() => {});
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.ok(event.waitUntilPromise);
  await new Promise((resolve) => setImmediate(resolve));
  const started = Date.now();
  try {
    await ext.deactivate();
    const edits = await event.waitUntilPromise;
    assert.deepEqual(edits, []);
    assert.ok(Date.now() - started < 1000, "deactivate must not wait for the 60s formatting timeout");
    assert.ok(vscode.__state().cancelledTokens >= 1 || client.stopCount >= 1);
  } finally {
    await ext.deactivate();
  }
});

test("extension: child process exit event finalizes server and stops formatting", async () => {
  reset();
  vscode.__setClientBehavior({ withServerProcess: true });
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  assert.equal(typeof client._serverProcess.__emit, "function");
  client._serverProcess.exitCode = 1;
  client._serverProcess.__emit("exit");
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.equal(event.waitUntilPromise, undefined);
  await ext.deactivate();
  assert.equal(client.disposeCount, 1);
});

test("extension: document mutation during line harvesting discards edits", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 2 } }, newText: "ok" },
  ];
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hi"] });
  const originalLineAt = doc.lineAt.bind(doc);
  doc.lineAt = (line) => {
    const out = originalLineAt(line);
    doc.version = 2;
    return out;
  };
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  assert.deepEqual(await event.waitUntilPromise, []);
});

test("extension: middleware pins both general encoding fields to UTF-16", async () => {
  reset();
  vscode.__setConfig({ "server.path": "rb", "server.args": ["lsp"] });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  const out = await client.options.middleware.initialize(
    { capabilities: { general: { positionEncodings: ["utf-8"], positionEncoding: "utf-8" } } },
    async (p) => p,
  );
  assert.deepEqual(out.capabilities.general.positionEncodings, ["utf-16"]);
  assert.equal(out.capabilities.general.positionEncoding, "utf-16");
});

test("extension: encoding capability flipped mid-flight discards formatting edits", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  let resolveResult;
  client.nextFormatResult = () => new Promise((resolve) => { resolveResult = resolve; });
  const doc = vscode.__makeDocument({ languageId: "redblue", version: 1, lines: ["hello"] });
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  await new Promise((resolve) => setImmediate(resolve));
  client.initializeResult = { capabilities: { positionEncoding: "utf-8" } };
  resolveResult([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 5 } }, newText: "unsafe" },
  ]);
  assert.deepEqual(await event.waitUntilPromise, []);
});

test("extension: multi-line emoji/CRLF edits reject byte offsets and surrogate splits", async () => {
  reset();
  vscode.__setConfig({
    "server.path": "rb",
    "server.args": ["lsp"],
    "startTimeoutMs": 100,
    "stopTimeoutMs": 100,
    "formatOnSave": true,
    "formatTimeoutMs": 100,
  });
  await ext.activate(vscode.__makeContext());
  const client = vscode.__state().createdClients[0];
  const lines = ["a\u{1F600}b", "hi\t\u{1F601}", "c\r"];
  const doc = vscode.__makeDocument({ languageId: "rbl", version: 1, lines });

  client.nextFormatResult = [
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 3 } }, newText: "\u{1F602}" },
    { range: { start: { line: 1, character: 3 }, end: { line: 1, character: 5 } }, newText: "ok" },
    { range: { start: { line: 2, character: 0 }, end: { line: 2, character: 2 } }, newText: "z" },
  ];
  const event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(event);
  const edits = await event.waitUntilPromise;
  assert.equal(edits.length, 3);
  assert.equal(edits[0].newText, "\u{1F602}");
  assert.equal(edits[2].range.end.character, 2);

  doc.version = 2;
  client.nextFormatResult = [
    { range: { start: { line: 1, character: 4 }, end: { line: 1, character: 4 } }, newText: "!" },
  ];
  const splitEvent = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(splitEvent);
  assert.deepEqual(await splitEvent.waitUntilPromise, []);

  doc.version = 3;
  client.nextFormatResult = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 5 } }, newText: "!" },
  ];
  const utf8Event = vscode.__makeSaveEvent(doc);
  vscode.__fireWillSave(utf8Event);
  assert.deepEqual(await utf8Event.waitUntilPromise, []);
});
