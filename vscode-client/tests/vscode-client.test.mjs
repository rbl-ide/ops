import test from "node:test";
import assert from "node:assert/strict";
import {
  DEFAULT_FORMAT_TIMEOUT_MS,
  DEFAULT_START_TIMEOUT_MS,
  DEFAULT_STOP_TIMEOUT_MS,
  MAX_FORMAT_TIMEOUT_MS,
  MAX_LSP_EDITS,
  MAX_LSP_NEW_TEXT_CHARS,
  MAX_LSP_TOTAL_NEW_TEXT_CHARS,
  MAX_CONCURRENT_FORMATTING_REQUESTS,
  MAX_START_TIMEOUT_MS,
  MAX_STOP_TIMEOUT_MS,
  PINNED_POSITION_ENCODING,
  SUPPORTED_LANGUAGES,
  CancelledError,
  ServerLifecycle,
  TimeoutError,
  assertMachineScopedConfig,
  canStartFormatting,
  decideFormatOnSave,
  isSupportedLanguage,
  isTrustedWorkspace,
  normalizeDocumentVersion,
  normalizeTimeoutMs,
  validateDocumentBounds,
  validateLspTextEdits,
  validateServerConfig,
  validateServerPositionEncoding,
  withTimeout,
} from "../src/logic.ts";

function runningLifecycle() {
  const lifecycle = new ServerLifecycle();
  lifecycle.handle("startRequested");
  lifecycle.handle("serverReady");
  return lifecycle;
}

test("lifecycle: crash transitions to stopped and preserves counters across restart", () => {
  const lifecycle = runningLifecycle();
  assert.deepEqual(lifecycle.state, { state: "running", generation: 1, exits: 0 });
  lifecycle.handle("serverExited");
  assert.deepEqual(lifecycle.state, { state: "stopped", generation: 1, exits: 1 });
  assert.equal(lifecycle.isRunning(), false);

  lifecycle.handle("startRequested");
  lifecycle.handle("serverReady");
  assert.deepEqual(lifecycle.state, { state: "running", generation: 2, exits: 1 });
  assert.equal(lifecycle.isRunning(), true);
});

test("lifecycle: duplicate/disallowed events are idempotent", () => {
  const lifecycle = new ServerLifecycle();
  lifecycle.handle("serverReady");
  lifecycle.handle("stopRequested");
  lifecycle.handle("serverExited");
  assert.deepEqual(lifecycle.state, { state: "stopped", generation: 0, exits: 0 });

  lifecycle.handle("startRequested");
  lifecycle.handle("serverExited");
  lifecycle.handle("serverExited");
  assert.deepEqual(lifecycle.state, { state: "stopped", generation: 0, exits: 1 });
});

test("timeout normalization rejects invalid values and clamps upper bound", () => {
  assert.equal(normalizeTimeoutMs(250, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS), 250);
  assert.equal(normalizeTimeoutMs(9999999, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS), MAX_FORMAT_TIMEOUT_MS);
  assert.equal(normalizeTimeoutMs(12.9, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS), 12);
  for (const bad of [NaN, Infinity, -Infinity, 0, -1, 0.5, "100", null, undefined, {}]) {
    assert.equal(normalizeTimeoutMs(bad, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS), undefined);
  }
});

test("document version validation rejects non-integers and invalid types", () => {
  assert.equal(normalizeDocumentVersion(0), 0);
  assert.equal(normalizeDocumentVersion(42), 42);
  for (const bad of [-1, 1.5, NaN, Infinity, "1", null, undefined, Number.MAX_SAFE_INTEGER + 1]) {
    assert.equal(normalizeDocumentVersion(bad), undefined);
  }
});

test("format decision validates timeout and version before allowing formatting", () => {
  const lifecycle = runningLifecycle();
  for (const timeout of [NaN, Infinity, -5, 0, "1000", null, undefined]) {
    const decision = decideFormatOnSave(true, true, lifecycle, true, timeout, 1);
    assert.equal(decision.shouldFormat, false);
    assert.equal(decision.reason, "invalid_timeout");
  }
  for (const version of [-1, 1.5, NaN, Infinity, "1", null, undefined]) {
    const decision = decideFormatOnSave(true, true, lifecycle, true, 1000, version);
    assert.equal(decision.shouldFormat, false);
    assert.equal(decision.reason, "invalid_version");
  }
  const clamped = decideFormatOnSave(true, true, lifecycle, true, MAX_FORMAT_TIMEOUT_MS * 10, 3);
  assert.equal(clamped.shouldFormat, true);
  assert.equal(clamped.reason, "format");
  assert.equal(clamped.timeoutMs, MAX_FORMAT_TIMEOUT_MS);
  assert.equal(clamped.version, 3);
});

test("format decision preserves guard ordering and crash refusal", () => {
  const lifecycle = runningLifecycle();
  assert.equal(decideFormatOnSave(false, true, lifecycle, false, 1000, 1).reason, "not_save");
  assert.equal(decideFormatOnSave(false, true, lifecycle, true, 1000, 1).reason, "disabled");
  assert.equal(decideFormatOnSave(true, false, lifecycle, true, 1000, 1).reason, "unsupported_language");
  lifecycle.handle("serverExited");
  const crashed = decideFormatOnSave(true, true, lifecycle, true, 1000, 1);
  assert.equal(crashed.shouldFormat, false);
  assert.equal(crashed.reason, "server_not_running");
});

test("format edits: valid sorted non-overlapping edits pass", () => {
  const result = validateLspTextEdits(
    [
      { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 2 } }, newText: "to" },
      { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 0 } }, newText: "x" },
    ],
    { lineCount: 2, lineLengths: [3, 0], lineTexts: ["abc", ""] },
  );
  assert.equal(result.rejected, false);
  assert.equal(result.edits.length, 2);
});

test("format edits: null/empty payloads are valid no-ops", () => {
  assert.deepEqual(validateLspTextEdits(null), { edits: [], rejected: false });
  assert.deepEqual(validateLspTextEdits(undefined), { edits: [], rejected: false });
  assert.deepEqual(validateLspTextEdits([]), { edits: [], rejected: false });
});

test("format edits: malformed shapes are rejected as a whole", () => {
  const badPayloads = [
    "not-an-array",
    {},
    123,
    [null],
    [{}],
    [{ range: null, newText: "" }],
    [{ range: { start: { line: 0, character: 0 } }, newText: "" }],
    [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: 5 }],
    [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } } }],
    [{ range: { start: { line: -1, character: 0 }, end: { line: 0, character: 1 } }, newText: "" }],
    [{ range: { start: { line: 0, character: -1 }, end: { line: 0, character: 1 } }, newText: "" }],
    [{ range: { start: { line: 0, character: 0.5 }, end: { line: 0, character: 1 } }, newText: "" }],
    [{ range: { start: { line: NaN, character: 0 }, end: { line: 0, character: 1 } }, newText: "" }],
    [{ range: { start: { line: "0", character: 0 }, end: { line: 0, character: 1 } }, newText: "" }],
    [{ range: { start: { line: 0, character: 2 }, end: { line: 0, character: 1 } }, newText: "" }],
    [{ range: { start: { line: 1, character: 0 }, end: { line: 0, character: 1 } }, newText: "" }],
  ];
  const bounds = { lineCount: 2, lineLengths: [3, 2], lineTexts: ["abc", "de"] };
  for (const payload of badPayloads) {
    const result = validateLspTextEdits(payload, bounds);
    assert.equal(result.rejected, true, `expected rejection for ${JSON.stringify(payload)}`);
    assert.deepEqual(result.edits, []);
  }
});

test("format edits: out-of-document, overlapping, unsorted, and oversized payloads reject", () => {
  const bounds = { lineCount: 2, lineLengths: [4, 3], lineTexts: ["abcd", "efg"] };
  const outsideLine = [
    { range: { start: { line: 2, character: 0 }, end: { line: 2, character: 0 } }, newText: "x" },
  ];
  assert.equal(validateLspTextEdits(outsideLine, bounds).rejected, true);

  const outsideChar = [
    { range: { start: { line: 0, character: 4 }, end: { line: 0, character: 5 } }, newText: "x" },
  ];
  assert.equal(validateLspTextEdits(outsideChar, bounds).rejected, true);

  const overlap = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 3 } }, newText: "a" },
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 4 } }, newText: "b" },
  ];
  assert.equal(validateLspTextEdits(overlap, bounds).rejected, true);

  const unsorted = [
    { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 1 } }, newText: "a" },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "b" },
  ];
  assert.equal(validateLspTextEdits(unsorted, bounds).rejected, true);

  const hugeText = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x".repeat(MAX_LSP_NEW_TEXT_CHARS + 1) },
  ];
  assert.equal(validateLspTextEdits(hugeText).rejected, true);

  const tooMany = Array.from({ length: MAX_LSP_EDITS + 1 }, () => ({
    range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } },
    newText: "",
  }));
  assert.equal(validateLspTextEdits(tooMany).rejected, true);

  assert.equal(validateLspTextEdits([], { lineCount: 1, lineLengths: [0, 1] }).rejected, true);
  assert.equal(validateLspTextEdits([], { lineCount: 1, lineLengths: [1], lineTexts: ["a"] }).rejected, false);
});

test("format edits: same-position inserts preserve deterministic array ordering", () => {
  const result = validateLspTextEdits([
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "a" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "b" },
  ], { lineCount: 1, lineLengths: [3], lineTexts: ["abc"] });
  assert.equal(result.rejected, false);
  assert.equal(result.edits.length, 2);
  assert.deepEqual(result.edits.map((edit) => edit.newText), ["a", "b"]);

  // Replacement then insert at same boundary is deterministic (non-overlapping, different starts).
  const boundary = validateLspTextEdits([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "A" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "B" },
  ], { lineCount: 1, lineLengths: [3], lineTexts: ["abc"] });
  assert.equal(boundary.rejected, false);
  assert.deepEqual(boundary.edits.map((e) => e.newText), ["A", "B"]);

  // Insert then replacement at same position is ambiguous and must be rejected.
  const ambiguous = validateLspTextEdits([
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "B" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 2 } }, newText: "A" },
  ], { lineCount: 1, lineLengths: [3], lineTexts: ["abc"] });
  assert.equal(ambiguous.rejected, true);

  // Replace/remove followed by any same-start edit is ambiguous and must be rejected.
  const replaceThenReplace = validateLspTextEdits([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "A" },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "B" },
  ], { lineCount: 1, lineLengths: [3], lineTexts: ["abc"] });
  assert.equal(replaceThenReplace.rejected, true);
});

test("format edits: missing line text/length bounds are rejected when bounds provided", () => {
  const edit = [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x" }];
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineLengths: [1] }).rejected, true);
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineTexts: ["a"] }).rejected, true);
  assert.equal(validateLspTextEdits(edit, { lineCount: 1 }).rejected, true);
  // no bounds means structural-only validation (extension always supplies bounds)
  assert.equal(validateLspTextEdits(edit).rejected, false);
});

test("format edits: malformed lineLengths entries (NaN/float/negative/string) are rejected", () => {
  const edit = [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x" }];
  for (const badLen of [NaN, Infinity, -1, 1.5, "1", null, undefined]) {
    const bounds = { lineCount: 1, lineLengths: [badLen], lineTexts: ["a"] };
    assert.equal(validateLspTextEdits(edit, bounds).rejected, true, `lineLength ${String(badLen)} should reject`);
    assert.equal(validateDocumentBounds(bounds), false, `bounds with ${String(badLen)} should be invalid`);
  }
  // Mismatched text/length also rejected
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineLengths: [2], lineTexts: ["a"] }).rejected, true);
  assert.equal(validateDocumentBounds({ lineCount: 1, lineLengths: [2], lineTexts: ["a"] }), false);
});

test("format edits: UTF-8 byte-offset-like positions are rejected under UTF-16 bounds", () => {
  // "a😀b" is 4 UTF-16 code units but 6 UTF-8 bytes; a UTF-8 byte offset for 'b' would be 5.
  const line = "a😀b";
  const bounds = { lineCount: 1, lineLengths: [line.length], lineTexts: [line] };
  const utf8OffsetForB = Buffer.byteLength("a😀", "utf8"); // 5
  assert.equal(utf8OffsetForB, 5);
  const rejected = validateLspTextEdits([
    { range: { start: { line: 0, character: utf8OffsetForB }, end: { line: 0, character: utf8OffsetForB } }, newText: "x" },
  ], bounds);
  assert.equal(rejected.rejected, true);
  // A byte-offset landing inside the surrogate pair is also rejected.
  assert.equal(validateLspTextEdits([
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "x" },
  ], bounds).rejected, true);
});


test("format edits: surrogate-pair boundaries are enforced (emoji/non-ASCII)", () => {
  const line = "a😀b"; // 'a'(1) + emoji(2 UTF-16 units) + 'b'(1) = 4
  const bounds = { lineCount: 1, lineLengths: [line.length], lineTexts: [line] };
  assert.equal(line.length, 4);
  // Valid positions: 0,1,3,4 (before 'a', before emoji, after emoji, end)
  for (const ch of [0, 1, 3, 4]) {
    const r = validateLspTextEdits([{ range: { start: { line: 0, character: ch }, end: { line: 0, character: ch } }, newText: "" }], bounds);
    assert.equal(r.rejected, false, `char ${ch} should be valid boundary`);
  }
  // Invalid: inside surrogate pair (index 2)
  const inside = validateLspTextEdits([{ range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "x" }], bounds);
  assert.equal(inside.rejected, true);
  // Replacement that splits pair at end is also rejected
  const splitEnd = validateLspTextEdits([{ range: { start: { line: 0, character: 1 }, end: { line: 0, character: 2 } }, newText: "x" }], bounds);
  assert.equal(splitEnd.rejected, true);
});

test("format edits: non-ASCII and CRLF text bounds are validated by UTF-16 code units", () => {
  const crlfLine = "héllo"; // includes non-ascii, VS Code lineAt().text excludes EOL
  const bounds = { lineCount: 2, lineLengths: [crlfLine.length, 0], lineTexts: [crlfLine, ""] };
  assert.equal(validateLspTextEdits([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: crlfLine.length } }, newText: "hello" }
  ], bounds).rejected, false);
  // Character beyond UTF-16 length rejected
  assert.equal(validateLspTextEdits([
    { range: { start: { line: 0, character: crlfLine.length + 1 }, end: { line: 0, character: crlfLine.length + 1 } }, newText: "x" }
  ], bounds).rejected, true);
  // CRLF content: line text in VS Code excludes EOL; bounds reflect actual line text length.
  const bounds2 = { lineCount: 1, lineLengths: [3], lineTexts: ["ab\t"] };
  assert.equal(validateDocumentBounds(bounds2), true);
  assert.equal(validateLspTextEdits([
    { range: { start: { line: 0, character: 3 }, end: { line: 0, character: 3 } }, newText: "x" }
  ], bounds2).rejected, false);
  assert.equal(validateLspTextEdits([
    { range: { start: { line: 0, character: 4 }, end: { line: 0, character: 4 } }, newText: "x" }
  ], bounds2).rejected, true);
});

test("format edits: total newText cap is enforced as a whole-payload rejection", () => {
  const bounds = { lineCount: 1, lineLengths: [0], lineTexts: [""] };
  // exactly at per-edit cap is ok
  const ok = validateLspTextEdits([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "a".repeat(MAX_LSP_NEW_TEXT_CHARS) }
  ], bounds);
  assert.equal(ok.rejected, false);

  // exact total cap boundary: accepted when sum == MAX_LSP_TOTAL_NEW_TEXT_CHARS
  const part = MAX_LSP_TOTAL_NEW_TEXT_CHARS / 4;
  const atTotal = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "b".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "c".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "d".repeat(part) },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "e".repeat(part) },
  ];
  assert.equal(atTotal.reduce((n, e) => n + e.newText.length, 0), MAX_LSP_TOTAL_NEW_TEXT_CHARS);
  const atBoundary = validateLspTextEdits(atTotal, bounds);
  assert.equal(atBoundary.rejected, false);
  assert.equal(atBoundary.edits.length, 4);

  // total cap exceeded across multiple edits rejects whole payload (no partial apply)
  const chunk = "x".repeat(300000);
  const overTotal = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: chunk },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: chunk },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: chunk },
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: chunk },
  ];
  const total = overTotal.reduce((n, e) => n + e.newText.length, 0);
  assert.ok(total > MAX_LSP_TOTAL_NEW_TEXT_CHARS);
  const rejected = validateLspTextEdits(overTotal, bounds);
  assert.equal(rejected.rejected, true);
  assert.deepEqual(rejected.edits, []);
});

test("position encoding validation pins UTF-16 and rejects others/malformed", () => {
  assert.equal(validateServerPositionEncoding(undefined), PINNED_POSITION_ENCODING);
  assert.equal(validateServerPositionEncoding(null), PINNED_POSITION_ENCODING);
  assert.equal(validateServerPositionEncoding({}), PINNED_POSITION_ENCODING);
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-16" }), "utf-16");
  assert.equal(validateServerPositionEncoding({ general: { positionEncoding: "utf-16" } }), "utf-16");
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-8" }), undefined);
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-32" }), undefined);
  assert.equal(validateServerPositionEncoding({ general: { positionEncoding: "utf-8" } }), undefined);
  assert.equal(validateServerPositionEncoding("bad"), undefined);
  // Throwing getter fails closed
  const hostile = {};
  Object.defineProperty(hostile, "positionEncoding", { get() { throw new Error("boom"); } });
  assert.equal(validateServerPositionEncoding(hostile), undefined);
});

test("supported languages and trust checks are fail-closed", () => {
  for (const lang of SUPPORTED_LANGUAGES) assert.equal(isSupportedLanguage(lang), true);
  for (const bad of ["typescript", "", null, undefined, {}, "redblue-config"]) assert.equal(isSupportedLanguage(bad), false);
  assert.equal(isTrustedWorkspace({ isTrusted: true }), true);
  assert.equal(isTrustedWorkspace({ isTrusted: false }), false);
  assert.equal(isTrustedWorkspace({}), false);
  assert.equal(isTrustedWorkspace(undefined), false);
  const hostileWorkspace = {};
  Object.defineProperty(hostileWorkspace, "isTrusted", { get() { throw new Error("boom"); } });
  assert.equal(isTrustedWorkspace(hostileWorkspace), false);
});

test("machine-scoped config rejects workspace/workspaceFolder overrides and throwing inspectors", () => {
  assert.doesNotThrow(() => assertMachineScopedConfig({}, "server.path"));
  assert.doesNotThrow(() => assertMachineScopedConfig({ inspect() { return { globalValue: "rb" }; } }, "server.path"));
  assert.throws(() => assertMachineScopedConfig({ inspect() { return { workspaceValue: "rb" }; } }, "server.path"));
  assert.throws(() => assertMachineScopedConfig({ inspect() { return { workspaceFolderValue: "rb" }; } }, "server.path"));
  // throwing inspector should not be treated as override (fail-open on inspect only), but throwing scoped value getter fails closed
  assert.doesNotThrow(() => assertMachineScopedConfig({ inspect() { throw new Error("boom"); } }, "server.path"));
  const hostileInspect = { inspect() { return { get workspaceValue() { throw new Error("boom"); } }; } };
  assert.throws(() => assertMachineScopedConfig(hostileInspect, "server.path"));
});

test("withTimeout: invalid timeout falls back to default and rejects on timeout", async () => {
  const realSetTimeout = globalThis.setTimeout;
  let observedDelay;
  globalThis.setTimeout = (fn, delay, ...args) => {
    observedDelay = delay;
    return realSetTimeout(fn, 0, ...args);
  };
  try {
    await assert.rejects(
      () => withTimeout(new Promise(() => {}), NaN, "fallback"),
      (error) => error instanceof TimeoutError && /fallback timed out after 1000ms/.test(error.message),
    );
    assert.equal(observedDelay, DEFAULT_FORMAT_TIMEOUT_MS);
  } finally {
    globalThis.setTimeout = realSetTimeout;
  }
});

test("withTimeout: invalid max timeout falls back to default max", async () => {
  const realSetTimeout = globalThis.setTimeout;
  let observedDelay;
  globalThis.setTimeout = (fn, delay, ...args) => {
    observedDelay = delay;
    return realSetTimeout(fn, 0, ...args);
  };
  try {
    await assert.rejects(
      () => withTimeout(new Promise(() => {}), 5000, "max-fallback", undefined, NaN),
      (error) => error instanceof TimeoutError && /max-fallback timed out after 1000ms/.test(error.message),
    );
    assert.equal(observedDelay, DEFAULT_FORMAT_TIMEOUT_MS);
  } finally {
    globalThis.setTimeout = realSetTimeout;
  }
});

test("concurrent formatting limit is bounded", () => {
  assert.equal(canStartFormatting(0), true);
  assert.equal(canStartFormatting(MAX_CONCURRENT_FORMATTING_REQUESTS - 1), true);
  assert.equal(canStartFormatting(MAX_CONCURRENT_FORMATTING_REQUESTS), false);
  assert.equal(canStartFormatting(-1), false);
  assert.equal(canStartFormatting(1.5), false);
  assert.equal(canStartFormatting(NaN), false);
});

test("server config validation enforces types and bounds", () => {
  const valid = validateServerConfig("rb", ["lsp"], 500, 250);
  assert.deepEqual(valid, { command: "rb", args: ["lsp"], startTimeoutMs: 500, stopTimeoutMs: 250 });

  const defaults = validateServerConfig(" rb ", [], undefined, undefined);
  assert.equal(defaults.command, "rb");
  assert.equal(defaults.startTimeoutMs, DEFAULT_START_TIMEOUT_MS);
  assert.equal(defaults.stopTimeoutMs, DEFAULT_STOP_TIMEOUT_MS);

  const clamped = validateServerConfig("rb", [], MAX_START_TIMEOUT_MS * 5, MAX_START_TIMEOUT_MS * 5);
  assert.equal(clamped.startTimeoutMs, MAX_START_TIMEOUT_MS);

  for (const badCommand of ["", "   ", null, 5, "rb\0--evil", "rb\n--evil", "rb\t", "rb\u0085--evil", "rb\u2028--evil"]) {
    assert.throws(() => validateServerConfig(badCommand, ["lsp"]));
  }

  for (const badArgs of [null, undefined, {}, "lsp", ["ok", 1], ["ok", "a\nb"], ["ok", "a\u0000b"], Array(257).fill("x")]) {
    assert.throws(() => validateServerConfig("rb", badArgs));
  }
  assert.throws(() => validateServerConfig("rb", ["lsp"], 0, 100));
  assert.throws(() => validateServerConfig("rb", ["lsp"], 100, 0));
  assert.throws(() => validateServerConfig("rb", ["lsp"], NaN, 100));
  assert.throws(() => validateServerConfig("rb", ["lsp"], 100, Infinity));
});

test("withTimeout: invalid timeout falls back to default and does not hang on immediate resolve", async () => {
  const resolved = await withTimeout(Promise.resolve(42), NaN, "op");
  assert.equal(resolved, 42);
});

test("withTimeout: times out and calls onTimeout once; late resolve does not flip result", async () => {
  let calls = 0;
  await assert.rejects(
    () => withTimeout(new Promise((resolve) => setTimeout(() => resolve("ok"), 30)), 5, "slow", () => { calls += 1; }),
    (err) => err instanceof TimeoutError && /slow timed out after 5ms/.test(err.message),
  );
  assert.equal(calls, 1);
  await new Promise((r) => setTimeout(r, 40));
  assert.equal(calls, 1);
});

test("withTimeout: invalid timeout uses fallback bound and still rejects late work", async () => {
  await assert.rejects(
    () => withTimeout(new Promise(() => {}), -1, "bad", undefined, 10),
    (err) => err instanceof TimeoutError && /bad timed out after/.test(err.message),
  );
});

test("withTimeout: onTimeout errors do not mask timeout", async () => {
  await assert.rejects(
    () => withTimeout(new Promise(() => {}), 5, "boom", () => { throw new Error("cleanup"); }),
    (err) => err instanceof TimeoutError,
  );
});

test("validateDocumentBounds rejects malformed shapes", () => {
  assert.equal(validateDocumentBounds({ lineCount: 1, lineLengths: [1], lineTexts: ["a"] }), true);
  assert.equal(validateDocumentBounds({ lineCount: 1, lineLengths: [1], lineTexts: ["ab"] }), false);
  assert.equal(validateDocumentBounds({ lineCount: 1, lineLengths: [NaN], lineTexts: ["a"] }), false);
  assert.equal(validateDocumentBounds({ lineCount: -1, lineLengths: [], lineTexts: [] }), false);
  assert.equal(validateDocumentBounds(null), false);
});

test("withTimeout resolves before timeout and rejects on timeout/error", async () => {
  assert.equal(await withTimeout(Promise.resolve("ok"), 100, "fast"), "ok");
  await assert.rejects(
    () => withTimeout(new Promise(() => {}), 5, "hang"),
    (error) => error instanceof TimeoutError && /hang/.test(error.message),
  );
  await assert.rejects(
    () => withTimeout(Promise.reject(new Error("boom")), 100, "fast"),
    /boom/,
  );
  // invalid timeout falls back to default (does not hang/throw synchronously)
  assert.equal(await withTimeout(Promise.resolve("fallback"), NaN, "bad-timeout"), "fallback");
  // onTimeout hook is invoked
  let called = 0;
  await assert.rejects(
    () => withTimeout(new Promise(() => {}), 5, "hook", () => { called++; }),
    (error) => error instanceof TimeoutError,
  );
  assert.equal(called, 1);
  // late settlement after timeout must not throw or double-resolve
  let resolveLate;
  const late = new Promise((r) => { resolveLate = r; });
  await assert.rejects(() => withTimeout(late, 5, "late"), TimeoutError);
  resolveLate("late");
  await new Promise((r) => setTimeout(r, 10));
});

test("withTimeout: explicit abort cancels pending work, clears timer, and ignores late resolution", async () => {
  const realSetTimeout = globalThis.setTimeout;
  const realClearTimeout = globalThis.clearTimeout;
  let capturedTimer;
  let cleared = 0;
  let timeoutCalls = 0;
  let abort;
  globalThis.setTimeout = (...args) => {
    capturedTimer = realSetTimeout(...args);
    return capturedTimer;
  };
  globalThis.clearTimeout = (timer) => {
    cleared += 1;
    return realClearTimeout(timer);
  };
  try {
    let resolveLate;
    const late = new Promise((resolve) => { resolveLate = resolve; });
    const pending = withTimeout(
      late,
      60000,
      "abortable",
      () => { timeoutCalls += 1; },
      MAX_FORMAT_TIMEOUT_MS,
      (fn) => { abort = fn; },
    );
    assert.equal(typeof abort, "function");
    abort(new CancelledError("stopped"));
    await assert.rejects(() => pending, (error) => error instanceof CancelledError && /stopped/.test(error.message));
    assert.ok(capturedTimer);
    if (typeof capturedTimer.hasRef === "function") assert.equal(capturedTimer.hasRef(), true);
    assert.ok(cleared >= 1);
    resolveLate("late");
    await new Promise((resolve) => realSetTimeout(resolve, 10));
    assert.equal(timeoutCalls, 0);
  } finally {
    globalThis.setTimeout = realSetTimeout;
    globalThis.clearTimeout = realClearTimeout;
  }
});

test("format edits: bounds lineLengths must be safe non-negative integers", () => {
  const edit = [
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "x" },
  ];
  for (const bad of [NaN, Infinity, -Infinity, -1, 1.5, "3", null, undefined, Number.MAX_SAFE_INTEGER + 1]) {
    const result = validateLspTextEdits(edit, { lineCount: 1, lineLengths: [bad], lineTexts: ["a"] });
    assert.equal(result.rejected, true, `expected rejection for lineLength ${String(bad)}`);
  }
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineLengths: [1], lineTexts: ["a"] }).rejected, false);
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineLengths: [0], lineTexts: [""] }).rejected, true);
  assert.equal(validateLspTextEdits([{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x" }], { lineCount: 1, lineLengths: [0], lineTexts: [""] }).rejected, false);
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineLengths: [0], lineTexts: ["a"] }).rejected, true);
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineLengths: [1], lineTexts: [""] }).rejected, true);
  assert.equal(validateLspTextEdits(edit, { lineCount: NaN, lineLengths: [], lineTexts: [] }).rejected, true);
  assert.equal(validateLspTextEdits(edit, { lineCount: 1, lineLengths: [1, 2], lineTexts: ["a"] }).rejected, true);
});

test("format edits: UTF-16 surrogate pairs, emoji, and CRLF lines are validated", () => {
  const lineTexts = ["a\u{1F600}b", "c\r"];
  const bounds = { lineCount: 2, lineLengths: lineTexts.map((line) => line.length), lineTexts };
  const make = (line, startChar, endChar, newText = "x") => [
    { range: { start: { line, character: startChar }, end: { line, character: endChar } }, newText },
  ];

  // "a😀b" is 4 UTF-16 code units: a(0) high(1) low(2) b(3).
  assert.equal(validateLspTextEdits(make(0, 1, 3), bounds).rejected, false);
  assert.equal(validateLspTextEdits(make(0, 0, 4), bounds).rejected, false);
  assert.equal(validateLspTextEdits(make(0, 2, 2), bounds).rejected, true, "position inside surrogate pair");
  assert.equal(validateLspTextEdits(make(0, 1, 2), bounds).rejected, true, "range splitting surrogate pair");
  assert.equal(validateLspTextEdits(make(0, 0, 5), bounds).rejected, true, "past UTF-16 line length");
  assert.equal(validateLspTextEdits(make(1, 0, 2), bounds).rejected, false);
  assert.equal(validateLspTextEdits(make(1, 0, 3), bounds).rejected, true);

  // Missing lineLengths or lineTexts when bounds are supplied is rejected (fail closed).
  assert.equal(validateLspTextEdits(make(0, 2, 2), { lineCount: 2, lineTexts }).rejected, true);
  assert.equal(validateLspTextEdits(make(0, 1, 3), { lineCount: 2, lineTexts }).rejected, true);
  assert.equal(validateLspTextEdits([], { lineCount: 2, lineLengths: [4], lineTexts }).rejected, true);
  assert.equal(validateLspTextEdits([], { lineCount: 2, lineLengths: [4], lineTexts: ["a😀b"] }).rejected, true);
  assert.equal(validateLspTextEdits(make(0, 1, 3), { lineCount: 2, lineLengths: lineTexts.map((l) => l.length), lineTexts }).rejected, false);
});

test("format edits: exactly MAX_LSP_EDITS edits are accepted", () => {
  const atCap = Array.from({ length: MAX_LSP_EDITS }, () => ({
    range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } },
    newText: "",
  }));
  assert.equal(validateLspTextEdits(atCap).rejected, false);
});

test("format edits: per-edit and total new-text caps enforce exact boundaries", () => {
  const atPerEditCap = [
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x".repeat(MAX_LSP_NEW_TEXT_CHARS) },
  ];
  assert.equal(validateLspTextEdits(atPerEditCap).rejected, false);
  assert.equal(validateLspTextEdits([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x".repeat(MAX_LSP_NEW_TEXT_CHARS + 1) },
  ]).rejected, true);

  const chunk = "x".repeat(MAX_LSP_NEW_TEXT_CHARS);
  const exactTotal = Array.from({ length: MAX_LSP_TOTAL_NEW_TEXT_CHARS / MAX_LSP_NEW_TEXT_CHARS }, () => ({
    range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } },
    newText: chunk,
  }));
  assert.equal(validateLspTextEdits(exactTotal).rejected, false);
  const overTotal = [
    ...exactTotal,
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, newText: "x" },
  ];
  assert.equal(validateLspTextEdits(overTotal).rejected, true);
});

test("position encoding negotiation pins UTF-16 and rejects other encodings", () => {
  assert.equal(PINNED_POSITION_ENCODING, "utf-16");
  assert.equal(validateServerPositionEncoding(undefined), "utf-16");
  assert.equal(validateServerPositionEncoding(null), "utf-16");
  assert.equal(validateServerPositionEncoding({}), "utf-16");
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-16" }), "utf-16");
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-8" }), undefined);
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-32" }), undefined);
  assert.equal(validateServerPositionEncoding({ positionEncoding: 16 }), undefined);
  assert.equal(validateServerPositionEncoding({ general: { positionEncoding: "utf-16" } }), "utf-16");
  assert.equal(validateServerPositionEncoding({ general: { positionEncoding: "utf-8" } }), undefined);
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-16", general: { positionEncoding: "utf-8" } }), undefined);
  assert.equal(validateServerPositionEncoding({ general: [] }), undefined);
  assert.equal(validateServerPositionEncoding([]), undefined);
  assert.equal(validateServerPositionEncoding("utf-16"), undefined);
  const throwingCapabilities = {};
  Object.defineProperty(throwingCapabilities, "positionEncoding", {
    get() {
      throw new Error("malicious getter");
    },
  });
  assert.equal(validateServerPositionEncoding(throwingCapabilities), undefined);
  const throwingGeneral = { general: {} };
  Object.defineProperty(throwingGeneral.general, "positionEncoding", {
    get() {
      throw new Error("boom");
    },
  });
  assert.equal(validateServerPositionEncoding(throwingGeneral), undefined);
});

test("supported languages are fixed to the extension registration", () => {
  assert.deepEqual([...SUPPORTED_LANGUAGES], ["redblue", "rbl"]);
  assert.equal(isSupportedLanguage("redblue"), true);
  assert.equal(isSupportedLanguage("rbl"), true);
  assert.equal(isSupportedLanguage("typescript"), false);
  assert.equal(isSupportedLanguage(null), false);
});

test("withTimeout invalid timeout falls back to default and late settlement is ignored", async () => {
  assert.equal(await withTimeout(Promise.resolve("ok"), NaN, "invalid"), "ok");
  assert.equal(await withTimeout(Promise.resolve("ok"), 0, "invalid"), "ok");

  let resolveLate;
  const late = new Promise((resolve) => {
    resolveLate = resolve;
  });
  let timeoutCallbacks = 0;
  await assert.rejects(
    () => withTimeout(late, 5, "late", () => {
      timeoutCallbacks += 1;
    }),
    (error) => error instanceof TimeoutError && /late timed out after 5ms/.test(error.message),
  );
  assert.equal(timeoutCallbacks, 1);
  resolveLate("too late");
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(timeoutCallbacks, 1);

  const started = Date.now();
  await assert.rejects(
    () => withTimeout(new Promise(() => {}), -5, "fallback"),
    (error) => error instanceof TimeoutError && /fallback timed out after 1000ms/.test(error.message),
  );
  assert.ok(Date.now() - started >= 900);
});

test("workspace trust fails closed on missing, null, or non-boolean values", () => {
  assert.equal(isTrustedWorkspace({ isTrusted: true }), true);
  for (const bad of [undefined, null, {}, { isTrusted: false }, { isTrusted: "true" }, { isTrusted: 1 }, "trusted", true]) {
    assert.equal(isTrustedWorkspace(bad), false, `expected untrusted for ${String(bad)}`);
  }
  const throwing = {};
  Object.defineProperty(throwing, "isTrusted", { get() { throw new Error("boom"); } });
  assert.equal(isTrustedWorkspace(throwing), false);
});

test("machine-scope config rejects workspace and workspace-folder overrides", () => {
  const makeConfig = (inspection) => ({
    get: (_key, fallback) => fallback,
    inspect: () => inspection,
  });
  assert.doesNotThrow(() => assertMachineScopedConfig(makeConfig({}), "server.path"));
  assert.doesNotThrow(() => assertMachineScopedConfig(makeConfig({ globalValue: "/usr/bin/rb" }), "server.path"));
  assert.throws(() => assertMachineScopedConfig(makeConfig({ workspaceValue: "./rb" }), "server.path"), /machine scope only/);
  assert.throws(() => assertMachineScopedConfig(makeConfig({ workspaceFolderValue: ["lsp"] }), "server.args"), /machine scope only/);
  // malformed inspect must not crash
  assert.doesNotThrow(() => assertMachineScopedConfig({ inspect: () => { throw new Error("boom"); } }, "server.path"));
});

test("canStartFormatting enforces concurrency cap boundaries", () => {
  assert.equal(canStartFormatting(0), true);
  assert.equal(canStartFormatting(MAX_CONCURRENT_FORMATTING_REQUESTS - 1), true);
  assert.equal(canStartFormatting(MAX_CONCURRENT_FORMATTING_REQUESTS), false);
  assert.equal(canStartFormatting(-1), false);
  assert.equal(canStartFormatting(1.5), false);
  assert.equal(canStartFormatting(NaN), false);
});

test("edit validation: UTF-8 byte offsets and lone surrogates are handled safely", () => {
  // "a😀b" is 5 UTF-8 bytes but 4 UTF-16 code units.
  const lineTexts = ["a\u{1F600}b"];
  const bounds = { lineCount: 1, lineLengths: [4], lineTexts };
  const makeEdit = (start, end) => [
    { range: { start: { line: 0, character: start }, end: { line: 0, character: end } }, newText: "!" },
  ];
  assert.equal(validateLspTextEdits(makeEdit(0, 3), bounds).rejected, false);
  assert.equal(validateLspTextEdits(makeEdit(0, 4), bounds).rejected, false);
  assert.equal(validateLspTextEdits(makeEdit(0, 5), bounds).rejected, true, "UTF-8 byte offset");
  assert.equal(validateLspTextEdits(makeEdit(2, 3), bounds).rejected, true, "inside surrogate pair");
  assert.equal(validateLspTextEdits(makeEdit(0, 2), bounds).rejected, true, "cuts surrogate pair at end");

  // Unpaired surrogates: positions before/after the lone code unit are valid boundaries.
  const lone = ["x\ud800y", "\udc00z"];
  const loneBounds = { lineCount: 2, lineLengths: lone.map((l) => l.length), lineTexts: lone };
  assert.equal(validateLspTextEdits(makeEdit(0, 2), loneBounds).rejected, false);
  assert.equal(validateLspTextEdits(makeEdit(0, 1), loneBounds).rejected, false);
  assert.equal(validateLspTextEdits([{ range: { start: { line: 1, character: 0 }, end: { line: 1, character: 1 } }, newText: "!" }], loneBounds).rejected, false);
});

test("edit validation: replace then zero-width insert at same boundary is ordered deterministically", () => {
  const result = validateLspTextEdits([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 2 } }, newText: "AB" },
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "C" },
  ], { lineCount: 1, lineLengths: [2], lineTexts: ["ab"] });
  assert.equal(result.rejected, false);
  assert.deepEqual(result.edits.map((e) => e.newText), ["AB", "C"]);

  // A zero-width edit before a non-empty edit at the same boundary is rejected
  // because insert-before-replace ordering is ambiguous across clients.
  const ambiguous = validateLspTextEdits([
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "C" },
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 3 } }, newText: "AB" },
  ], { lineCount: 1, lineLengths: [3], lineTexts: ["abc"] });
  assert.equal(ambiguous.rejected, true);
});

test("withTimeout keeps timer referenced and isolates throwing onTimeout callbacks", async () => {
  const realSetTimeout = globalThis.setTimeout;
  let captured;
  globalThis.setTimeout = (...args) => {
    captured = realSetTimeout(...args);
    return captured;
  };
  try {
    await assert.rejects(
      () => withTimeout(new Promise(() => {}), 5, "boom", () => { throw new Error("cleanup"); }),
      (error) => error instanceof TimeoutError && /boom timed out after 5ms/.test(error.message),
    );
    assert.ok(captured);
    // Node timers expose hasRef(); if absent, at least ensure timer exists.
    if (typeof captured.hasRef === "function") assert.equal(captured.hasRef(), true);
  } finally {
    globalThis.setTimeout = realSetTimeout;
    if (captured) clearTimeout(captured);
  }
});

test("position encoding: malformed capabilities and conflicting general encoding fail closed", () => {
  assert.equal(validateServerPositionEncoding(null), "utf-16");
  for (const bad of ["utf-8", "utf-32", 16, true, ["utf-16"], () => "utf-16"]) {
    assert.equal(validateServerPositionEncoding(bad), undefined, `expected rejection for ${String(bad)}`);
  }
  assert.equal(validateServerPositionEncoding({ general: { positionEncoding: "utf-16" } }), "utf-16");
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-16", general: { positionEncoding: "utf-8" } }), undefined);
  assert.equal(validateServerPositionEncoding({ general: "utf-8" }), undefined);
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-16", general: { positionEncoding: "utf-16" } }), "utf-16");
  const badGeneral = {};
  Object.defineProperty(badGeneral, "positionEncoding", { get() { throw new Error("boom"); } });
  assert.equal(validateServerPositionEncoding({ general: badGeneral }), undefined);
});

test("validateDocumentBounds rejects malformed shapes and accepts valid UTF-16 bounds", () => {
  assert.equal(validateDocumentBounds({ lineCount: 1, lineLengths: [1], lineTexts: ["a"] }), true);
  assert.equal(validateDocumentBounds({ lineCount: 2, lineLengths: [4, 2], lineTexts: ["a😀b", "c\r"] }), true);
  assert.equal(validateDocumentBounds({ lineCount: 0, lineLengths: [], lineTexts: [] }), true);
  for (const bad of [
    null,
    undefined,
    [],
    "nope",
    { lineCount: -1, lineLengths: [], lineTexts: [] },
    { lineCount: 1.2, lineLengths: [1], lineTexts: ["a"] },
    { lineCount: 1, lineLengths: [1], lineTexts: ["a", "b"] },
    { lineCount: 1, lineLengths: [1, 2], lineTexts: ["a"] },
    { lineCount: 1, lineLengths: [NaN], lineTexts: ["a"] },
    { lineCount: 1, lineLengths: [-1], lineTexts: ["a"] },
    { lineCount: 1, lineLengths: [1.5], lineTexts: ["a"] },
    { lineCount: 1, lineLengths: ["1"], lineTexts: ["a"] },
    { lineCount: 1, lineLengths: [2], lineTexts: ["a"] },
    { lineCount: 1, lineLengths: [1], lineTexts: [1] },
  ]) {
    assert.equal(validateDocumentBounds(bad), false, `expected invalid bounds for ${JSON.stringify(bad)}`);
  }
  const throwing = {};
  Object.defineProperty(throwing, "lineCount", { get() { throw new Error("boom"); } });
  assert.equal(validateDocumentBounds(throwing), false);
});

test("normalizeTimeoutMs rejects bad fallbacks/max and floors valid values", () => {
  assert.equal(normalizeTimeoutMs(10.9, 100, 1000), 10);
  assert.equal(normalizeTimeoutMs(10, 100, 5), 5);
  assert.equal(normalizeTimeoutMs(10, -1, 100), undefined);
  assert.equal(normalizeTimeoutMs(10, 100, 0), undefined);
  assert.equal(normalizeTimeoutMs(10, NaN, 100), undefined);
  assert.equal(normalizeTimeoutMs(10, 100, NaN), undefined);
  // Fractional fallback/max that floor to zero are invalid, not 0ms timeouts.
  assert.equal(normalizeTimeoutMs(10, 0.5, 100), undefined);
  assert.equal(normalizeTimeoutMs(10, 100, 0.5), undefined);
  assert.equal(normalizeTimeoutMs(10, 100, 1.9), 1);
});

test("edit validation: hostile mutating bounds getters cannot bypass snapshot checks", () => {
  let reads = 0;
  const bounds = { lineCount: 1, lineTexts: ["a"] };
  Object.defineProperty(bounds, "lineLengths", {
    get() {
      reads += 1;
      // Valid on the first read, then tries to widen/poison later reads.
      return reads === 1 ? [1] : [NaN];
    },
  });
  const result = validateLspTextEdits([
    { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 1 } }, newText: "x" },
  ], bounds);
  assert.equal(result.rejected, false);
  assert.equal(reads, 1);

  let mutating = 0;
  const poisoned = { lineCount: 1, lineTexts: ["a"] };
  Object.defineProperty(poisoned, "lineLengths", {
    get() {
      mutating += 1;
      return mutating === 1 ? [1] : [NaN];
    },
  });
  const bad = validateLspTextEdits([
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "x" },
  ], poisoned);
  assert.equal(bad.rejected, true);
});

test("document bounds: validates safe integer line lengths and hostile accessors", () => {
  assert.equal(validateDocumentBounds(null), false);
  assert.equal(validateDocumentBounds([]), false);
  assert.equal(validateDocumentBounds({ lineCount: 0, lineLengths: [], lineTexts: [] }), true);
  assert.equal(validateDocumentBounds({ lineCount: -1, lineLengths: [], lineTexts: [] }), false);
  assert.equal(validateDocumentBounds({ lineCount: 1.5, lineLengths: [0], lineTexts: [""] }), false);
  assert.equal(validateDocumentBounds({ lineCount: NaN }), false);
  assert.equal(validateDocumentBounds({ lineCount: 1, lineLengths: [NaN], lineTexts: ["a"] }), false);
  assert.equal(validateDocumentBounds({ lineCount: 1, lineLengths: [1], lineTexts: ["ab"] }), false);
  const throwingBounds = { lineCount: 1 };
  Object.defineProperty(throwingBounds, "lineLengths", {
    get() {
      throw new Error("malicious bounds getter");
    },
  });
  assert.equal(validateDocumentBounds(throwingBounds), false);
  assert.equal(validateLspTextEdits([], throwingBounds).rejected, true);
});

test("edit validation: hostile throwing getters fail closed without throwing", () => {
  const throwingRange = {
    range: {},
    newText: "x",
  };
  Object.defineProperty(throwingRange.range, "start", {
    get() {
      throw new Error("malicious position getter");
    },
  });
  assert.equal(validateLspTextEdits([throwingRange], { lineCount: 1, lineLengths: [1], lineTexts: ["a"] }).rejected, true);
  const throwingText = { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } } };
  Object.defineProperty(throwingText, "newText", {
    get() {
      throw new Error("malicious text getter");
    },
  });
  assert.equal(validateLspTextEdits([throwingText]).rejected, true);
  const hostileWorkspace = {};
  Object.defineProperty(hostileWorkspace, "isTrusted", {
    get() {
      throw new Error("malicious trust getter");
    },
  });
  assert.equal(isTrustedWorkspace(hostileWorkspace), false);
  const hostileConfig = {
    get: (_key, fallback) => fallback,
    inspect: () => {
      throw new Error("malicious inspect getter");
    },
  };
  assert.doesNotThrow(() => assertMachineScopedConfig(hostileConfig, "server.path"));
});

test("edit validation: grapheme clusters, lone surrogates, and CRLF boundaries", () => {
  // Family emoji with ZWJ: 8 UTF-16 code units (3 emoji pairs + 2 ZWJs);
  // the trailing "e\u0301" combining sequence adds 2 more units.
  const family = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}";
  const lineTexts = [family + "e\u0301", "line\r"];
  const bounds = { lineCount: 2, lineLengths: lineTexts.map((line) => line.length), lineTexts };
  const make = (line, start, end) => [
    { range: { start: { line, character: start }, end: { line, character: end } }, newText: "!" },
  ];
  assert.equal(validateLspTextEdits(make(0, 1, 2), bounds).rejected, true, "inside first ZWJ emoji surrogate pair");
  assert.equal(validateLspTextEdits(make(0, 4, 5), bounds).rejected, true, "inside second ZWJ emoji surrogate pair");
  assert.equal(validateLspTextEdits(make(0, 0, family.length), bounds).rejected, false);
  const accentStart = family.length;
  assert.equal(validateLspTextEdits(make(0, accentStart, accentStart + 2), bounds).rejected, false);
  assert.equal(validateLspTextEdits(make(1, 0, lineTexts[1].length), bounds).rejected, false);
  assert.equal(validateLspTextEdits(make(1, 0, lineTexts[1].length + 1), bounds).rejected, true);

  // Lone surrogate at the end of a line is a valid UTF-16 boundary; splitting
  // an adjacent high/low surrogate pair is not.
  const loneBounds = { lineCount: 1, lineLengths: [1], lineTexts: ["\ud800"] };
  assert.equal(validateLspTextEdits(make(0, 0, 1), loneBounds).rejected, false);
  assert.equal(validateLspTextEdits(make(0, 1, 1), loneBounds).rejected, false);
});

test("position encoding: explicit null fields and malformed general fail closed", () => {
  assert.equal(validateServerPositionEncoding({ positionEncoding: null }), undefined);
  assert.equal(validateServerPositionEncoding({ positionEncoding: "utf-16", general: null }), undefined);
  assert.equal(validateServerPositionEncoding({ general: { positionEncoding: null } }), undefined);
  assert.equal(validateServerPositionEncoding({ general: { positionEncoding: "utf-16" } }), "utf-16");
});

test("withTimeout: late rejection after timeout does not re-trigger or leak", async () => {
  let rejectLate;
  const lateReject = new Promise((_resolve, reject) => {
    rejectLate = reject;
  });
  let callbacks = 0;
  await assert.rejects(
    () => withTimeout(lateReject, 5, "late-reject", () => {
      callbacks += 1;
    }),
    TimeoutError,
  );
  assert.equal(callbacks, 1);
  rejectLate(new Error("too late"));
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(callbacks, 1);
  // A late resolution after timeout is likewise ignored.
  let resolveLate;
  const lateResolve = new Promise((resolve) => {
    resolveLate = resolve;
  });
  await assert.rejects(() => withTimeout(lateResolve, 5, "late-resolve"), TimeoutError);
  resolveLate("late");
  await new Promise((resolve) => setTimeout(resolve, 10));
});

test("edit validation: zero-width edit ordering remains deterministic across chains", () => {
  const bounds = { lineCount: 1, lineLengths: [3], lineTexts: ["abc"] };
  const chained = validateLspTextEdits([
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "a" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "b" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 2 } }, newText: "c" },
  ], bounds);
  assert.equal(chained.rejected, true, "inserts followed by a replacement at the same position are ambiguous");

  const replaceThenInserts = validateLspTextEdits([
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 2 } }, newText: "c" },
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "a" },
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "b" },
  ], bounds);
  assert.equal(replaceThenInserts.rejected, false);
  assert.deepEqual(replaceThenInserts.edits.map((e) => e.newText), ["c", "a", "b"]);
});

test("edit validation: zero-width edit chains reject only ambiguous insert-before-replace", () => {
  const bounds = { lineCount: 1, lineLengths: [3], lineTexts: ["abc"] };
  const insertBeforeReplace = validateLspTextEdits([
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 1 } }, newText: "a" },
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 2 } }, newText: "b" },
  ], bounds);
  assert.equal(insertBeforeReplace.rejected, true);
  assert.deepEqual(insertBeforeReplace.edits, []);
  const replaceThenInsert = validateLspTextEdits([
    { range: { start: { line: 0, character: 1 }, end: { line: 0, character: 2 } }, newText: "b" },
    { range: { start: { line: 0, character: 2 }, end: { line: 0, character: 2 } }, newText: "a" },
  ], bounds);
  assert.equal(replaceThenInsert.rejected, false);
  assert.deepEqual(replaceThenInsert.edits.map((e) => e.newText), ["b", "a"]);
});

test("edit validation: null payload still rejects malformed or explicitly null bounds", () => {
  assert.equal(validateLspTextEdits(null, { lineCount: 1, lineLengths: [NaN], lineTexts: ["a"] }).rejected, true);
  assert.equal(validateLspTextEdits(null, { lineCount: 1, lineLengths: [1], lineTexts: [] }).rejected, true);
  assert.equal(validateLspTextEdits(undefined, { lineCount: -1, lineLengths: [], lineTexts: [] }).rejected, true);
  assert.equal(validateLspTextEdits(null, null).rejected, true);
  assert.equal(validateLspTextEdits([], { lineCount: 0, lineLengths: [], lineTexts: [] }).rejected, false);
});

test("withTimeout honors per-call maximum timeout cap and keeps default cap", async () => {
  assert.equal(await withTimeout(Promise.resolve("ok"), 200000, "large", undefined, 300000), "ok");
  const realSetTimeout = globalThis.setTimeout;
  let observedDelay;
  globalThis.setTimeout = (fn, delay, ...args) => {
    observedDelay = delay;
    return realSetTimeout(fn, 1, ...args);
  };
  try {
    await assert.rejects(
      () => withTimeout(new Promise(() => {}), 999999, "capped", undefined, 120000),
      (error) => error instanceof TimeoutError && /capped timed out after 120000ms/.test(error.message),
    );
    assert.equal(observedDelay, 120000);
  } finally {
    globalThis.setTimeout = realSetTimeout;
  }
});

test("server config: rejects relative executable paths and traversal segments", () => {
  for (const bad of [
    "./evil",
    "../evil",
    "bin/evil",
    "bin\\evil",
    ".\\evil",
    "/usr/bin/../evil/rb",
    "/usr/./bin/rb",
    "C:relative\\rb.exe",
    "rb;sh",
    "rb --flag",
    "$(evil)",
    ".",
    "..",
    "~",
  ]) {
    assert.throws(
      () => validateServerConfig(bad, ["lsp"]),
      /safe absolute executable path or command name/,
      `expected rejection for ${bad}`,
    );
  }
  assert.equal(validateServerConfig("rb", []).command, "rb");
  assert.equal(validateServerConfig("/usr/bin/rb", []).command, "/usr/bin/rb");
  assert.equal(validateServerConfig("C:\\Tools\\rb.exe", []).command, "C:\\Tools\\rb.exe");
  assert.equal(validateServerConfig("C:/Tools/rb.exe", []).command, "C:/Tools/rb.exe");
  assert.equal(validateServerConfig("\\\\server\\share\\rb.exe", []).command, "\\\\server\\share\\rb.exe");
  assert.equal(validateServerConfig("rb-1.2_lsp+", []).command, "rb-1.2_lsp+");
});

test("position encoding: advertised encoding arrays must only contain UTF-16", () => {
  assert.equal(validateServerPositionEncoding({ general: { positionEncodings: ["utf-16"] } }), "utf-16");
  assert.equal(validateServerPositionEncoding({ general: { positionEncodings: ["utf-16", "utf-16"] } }), "utf-16");
  assert.equal(validateServerPositionEncoding({ positionEncodings: ["utf-16"] }), "utf-16");
  for (const generalEncodings of [[], ["utf-8"], ["utf-16", "utf-8"], "utf-16", null, {}, Array(17).fill("utf-16")]) {
    assert.equal(
      validateServerPositionEncoding({ general: { positionEncodings: generalEncodings } }),
      undefined,
      `expected rejection for general.positionEncodings=${JSON.stringify(generalEncodings)}`,
    );
  }
  for (const topEncodings of [[], ["utf-8"], ["utf-16", "utf-8"], "utf-16", null]) {
    assert.equal(
      validateServerPositionEncoding({ positionEncoding: "utf-16", positionEncodings: topEncodings }),
      undefined,
      `expected rejection for positionEncodings=${JSON.stringify(topEncodings)}`,
    );
  }
});

test("server config: rejects option-like command names", () => {
  for (const bad of ["-", "-rb", "--lsp", "--", "-/usr/bin/rb"]) {
    assert.throws(
      () => validateServerConfig(bad, ["lsp"]),
      /safe absolute executable path or command name/,
      `expected rejection for ${bad}`,
    );
  }
  assert.equal(validateServerConfig("rb", []).command, "rb");
  assert.equal(validateServerConfig("rb-lsp", []).command, "rb-lsp");
});

test("edit validation: multi-line emoji + CRLF positions reject UTF-8 offsets and surrogate splits", () => {
  const lineTexts = ["a\u{1F600}b", "hi\t\u{1F601}", "c\r"];
  const bounds = { lineCount: lineTexts.length, lineLengths: lineTexts.map((l) => l.length), lineTexts };
  const make = (line, start, end, newText = "x") => [
    { range: { start: { line, character: start }, end: { line, character: end } }, newText },
  ];
  // Valid UTF-16 boundaries around the emoji on line 0 and line 1.
  assert.equal(validateLspTextEdits(make(0, 1, 3), bounds).rejected, false);
  assert.equal(validateLspTextEdits(make(1, 3, 5), bounds).rejected, false);
  assert.equal(validateLspTextEdits(make(2, 0, 2), bounds).rejected, false);
  // Surrogate-splitting boundaries on both emoji lines.
  assert.equal(validateLspTextEdits(make(0, 2, 2), bounds).rejected, true);
  assert.equal(validateLspTextEdits(make(0, 1, 2), bounds).rejected, true);
  assert.equal(validateLspTextEdits(make(1, 4, 4), bounds).rejected, true);
  assert.equal(validateLspTextEdits(make(1, 3, 4), bounds).rejected, true);
  // UTF-8 byte offsets overshoot the UTF-16 line length.
  assert.equal(validateLspTextEdits(make(0, Buffer.byteLength("a\u{1F600}", "utf8"), 4), bounds).rejected, true);
  assert.equal(validateLspTextEdits(make(2, 3, 3), bounds).rejected, true);
});
