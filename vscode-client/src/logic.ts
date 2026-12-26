export type ServerState = "stopped" | "starting" | "running" | "stopping";
export type ServerEvent = "startRequested" | "serverReady" | "stopRequested" | "serverExited";

export interface ServerSnapshot {
  state: ServerState;
  generation: number;
  exits: number;
}

export const DEFAULT_FORMAT_TIMEOUT_MS = 1000;
export const MAX_FORMAT_TIMEOUT_MS = 60000;
export const DEFAULT_START_TIMEOUT_MS = 10000;
export const MAX_START_TIMEOUT_MS = 120000;
export const DEFAULT_STOP_TIMEOUT_MS = 5000;
export const MAX_STOP_TIMEOUT_MS = 30000;

export const MAX_LSP_EDITS = 10000;
export const MAX_LSP_NEW_TEXT_CHARS = 262144;
export const MAX_LSP_TOTAL_NEW_TEXT_CHARS = 1048576;
export const MAX_SERVER_ARGS = 256;
export const MAX_CONCURRENT_FORMATTING_REQUESTS = 4;

/** Languages registered by the extension and mirrored by modules/VscodeClient.rbl. */
export const SUPPORTED_LANGUAGES = ["redblue", "rbl"] as const;

export function isSupportedLanguage(language: unknown): boolean {
  return typeof language === "string" && (SUPPORTED_LANGUAGES as readonly string[]).includes(language);
}

/** LSP 3.17 position encodings. The client pins UTF-16 (VS Code native). */
export type PositionEncoding = "utf-16" | "utf-8" | "utf-32";
export const PINNED_POSITION_ENCODING: PositionEncoding = "utf-16";

/**
 * Validate the server's negotiated positionEncoding capability. LSP defaults to
 * UTF-16 when the field is absent; any other encoding is rejected because the
 * extension validates and applies edits in UTF-16 code units. Malformed
 * capability objects (including throwing getters) fail closed.
 */
export function validateServerPositionEncoding(capabilities: unknown): PositionEncoding | undefined {
  if (capabilities === undefined || capabilities === null) return PINNED_POSITION_ENCODING;
  if (!isRecord(capabilities)) return undefined;
  try {
    const encoding = capabilities.positionEncoding;
    if (encoding !== undefined) {
      if (encoding !== PINNED_POSITION_ENCODING) return undefined;
    }
    const general = capabilities.general;
    if (general !== undefined) {
      if (!isRecord(general)) return undefined;
      const generalEncoding = general.positionEncoding;
      if (generalEncoding !== undefined) {
        if (generalEncoding !== PINNED_POSITION_ENCODING) return undefined;
      }
      const generalEncodings = general.positionEncodings;
      if (generalEncodings !== undefined) {
        if (!Array.isArray(generalEncodings)) return undefined;
        if (generalEncodings.length === 0 || generalEncodings.length > 16) return undefined;
        for (const encoding of generalEncodings) {
          if (encoding !== PINNED_POSITION_ENCODING) return undefined;
        }
      }
    }
    const legacyEncodings = capabilities.positionEncodings;
    if (legacyEncodings !== undefined) {
      if (!Array.isArray(legacyEncodings)) return undefined;
      if (legacyEncodings.length === 0 || legacyEncodings.length > 16) return undefined;
      for (const encoding of legacyEncodings) {
        if (encoding !== PINNED_POSITION_ENCODING) return undefined;
      }
    }
  } catch {
    return undefined;
  }
  return PINNED_POSITION_ENCODING;
}

/** Deterministic lifecycle transitions, matching modules/VscodeClient.rbl. */
export class ServerLifecycle {
  private snapshot: ServerSnapshot = { state: "stopped", generation: 0, exits: 0 };

  get state(): ServerSnapshot {
    return { ...this.snapshot };
  }

  handle(event: ServerEvent): ServerSnapshot {
    const next = { ...this.snapshot };
    switch (event) {
      case "startRequested":
        if (next.state === "stopped") next.state = "starting";
        break;
      case "serverReady":
        if (next.state === "starting") {
          next.state = "running";
          next.generation += 1;
        }
        break;
      case "stopRequested":
        if (next.state === "running" || next.state === "starting") next.state = "stopping";
        break;
      case "serverExited":
        if (next.state !== "stopped") {
          next.state = "stopped";
          next.exits += 1;
        }
        break;
    }
    this.snapshot = next;
    return this.state;
  }

  isRunning(): boolean {
    return this.snapshot.state === "running";
  }
}

export interface FormatDecision {
  shouldFormat: boolean;
  reason:
    | "not_save"
    | "disabled"
    | "unsupported_language"
    | "server_not_running"
    | "invalid_timeout"
    | "invalid_version"
    | "format";
  timeoutMs: number;
  version: number;
}

/**
 * Validate and bound a timeout setting. Returns undefined for wrong types,
 * non-finite values, and non-positive values. Valid values are clamped to max.
 */
export function normalizeTimeoutMs(value: unknown, fallback: number, max: number): number | undefined {
  if (typeof value !== "number" || !Number.isFinite(value)) return undefined;
  if (!Number.isFinite(fallback) || Math.floor(fallback) <= 0) return undefined;
  if (!Number.isFinite(max) || Math.floor(max) <= 0) return undefined;
  const floored = Math.floor(value);
  if (floored <= 0) return undefined;
  return Math.min(floored, Math.floor(max));
}

export function normalizeDocumentVersion(value: unknown): number | undefined {
  if (typeof value !== "number" || !Number.isFinite(value)) return undefined;
  if (!Number.isSafeInteger(value) || value < 0) return undefined;
  return value;
}

/** Fail closed: only an explicitly trusted workspace may spawn a local server. */
export function isTrustedWorkspace(workspace: unknown): boolean {
  try {
    return isRecord(workspace) && workspace.isTrusted === true;
  } catch {
    return false;
  }
}

export interface ConfigInspection {
  defaultValue?: unknown;
  globalValue?: unknown;
  workspaceValue?: unknown;
  workspaceFolderValue?: unknown;
  [key: string]: unknown;
}

export interface ScopedConfig {
  get<T>(key: string, defaultValue: T): T;
  inspect?(key: string): ConfigInspection | undefined;
}

/**
 * Reject machine-scoped server settings that were overridden in workspace or
 * workspace-folder scope. Repository content must never be able to redirect
 * which executable the extension spawns, even if a host ignores `scope: machine`.
 */
export function assertMachineScopedConfig(config: unknown, key: string): void {
  if (!isRecord(config)) return;
  const inspect = config.inspect;
  if (typeof inspect !== "function") return;
  let inspected: unknown;
  try {
    inspected = inspect.call(config, key);
  } catch {
    return;
  }
  if (!isRecord(inspected)) return;
  for (const scope of ["workspaceValue", "workspaceFolderValue"] as const) {
    let scopedValue: unknown;
    try {
      scopedValue = inspected[scope];
    } catch {
      throw new Error(`${key} must be configured in machine scope only`);
    }
    if (scopedValue !== undefined) {
      throw new Error(`${key} must be configured in machine scope only`);
    }
  }
}

/** Bound concurrent in-flight formatting requests per server instance. */
export function canStartFormatting(activeRequests: number): boolean {
  return (
    Number.isSafeInteger(activeRequests) &&
    activeRequests >= 0 &&
    activeRequests < MAX_CONCURRENT_FORMATTING_REQUESTS
  );
}

export interface ValidatedServerConfig {
  command: string;
  args: string[];
  startTimeoutMs: number;
  stopTimeoutMs: number;
}

function hasControlChars(value: string): boolean {
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i);
    if (code < 0x20 || code === 0x7f || (code >= 0x80 && code <= 0x9f)) return true;
    if (code === 0x2028 || code === 0x2029) return true;
  }
  return false;
}

/**
 * Reject relative executable paths (for example `./evil`) while allowing bare
 * command names resolved through PATH and absolute executable paths. Path
 * traversal segments are rejected even in absolute paths.
 */
function isSafeServerCommand(command: string): boolean {
  if (command.includes("/") || command.includes("\\")) {
    const absolute = command.startsWith("/") || /^[A-Za-z]:[\\/]/.test(command) || command.startsWith("\\\\");
    if (!absolute) return false;
    const segments = command.split(/[\\/]+/);
    if (segments.some((segment) => segment === "." || segment === "..")) return false;
    return true;
  }
  // Reject option-like names (e.g. `--lsp`) and relative dot segments so
  // spawn(..., { shell: false }) cannot confuse argv[0] with a flag.
  return (
    !command.startsWith("-") &&
    command !== "." &&
    command !== ".." &&
    /^[A-Za-z0-9._+-]+$/.test(command)
  );
}

/** Validate machine-scoped server settings before spawning a process. */
export function validateServerConfig(
  commandRaw: unknown,
  argsRaw: unknown,
  startTimeoutRaw?: unknown,
  stopTimeoutRaw?: unknown,
): ValidatedServerConfig {
  if (typeof commandRaw !== "string") {
    throw new Error("redblue.server.path must be a non-empty string");
  }
  if (hasControlChars(commandRaw)) {
    throw new Error("redblue.server.path must be a non-empty string without control characters");
  }
  const command = commandRaw.trim();
  if (!command || command.length > 4096) {
    throw new Error("redblue.server.path must be a non-empty string without control characters");
  }
  if (!isSafeServerCommand(command)) {
    throw new Error("redblue.server.path must be a safe absolute executable path or command name");
  }
  if (!Array.isArray(argsRaw) || argsRaw.length > MAX_SERVER_ARGS) {
    throw new Error("redblue.server.args must be an array of strings");
  }
  const args: string[] = [];
  for (const arg of argsRaw) {
    if (typeof arg !== "string" || arg.length > 4096 || hasControlChars(arg)) {
      throw new Error("redblue.server.args entries must be strings without control characters");
    }
    args.push(arg);
  }
  const startTimeoutMs =
    startTimeoutRaw === undefined
      ? DEFAULT_START_TIMEOUT_MS
      : normalizeTimeoutMs(startTimeoutRaw, DEFAULT_START_TIMEOUT_MS, MAX_START_TIMEOUT_MS);
  if (startTimeoutMs === undefined) {
    throw new Error("redblue.server.startTimeoutMs must be a positive finite number");
  }
  const stopTimeoutMs =
    stopTimeoutRaw === undefined
      ? DEFAULT_STOP_TIMEOUT_MS
      : normalizeTimeoutMs(stopTimeoutRaw, DEFAULT_STOP_TIMEOUT_MS, MAX_STOP_TIMEOUT_MS);
  if (stopTimeoutMs === undefined) {
    throw new Error("redblue.server.stopTimeoutMs must be a positive finite number");
  }
  return { command, args, startTimeoutMs, stopTimeoutMs };
}

export function decideFormatOnSave(
  enabled: boolean,
  languageSupported: boolean,
  lifecycle: ServerLifecycle,
  isSave: boolean,
  timeoutMs: number,
  version: number,
): FormatDecision {
  if (!isSave) {
    return {
      shouldFormat: false,
      reason: "not_save",
      timeoutMs: normalizeTimeoutMs(timeoutMs, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS) ?? DEFAULT_FORMAT_TIMEOUT_MS,
      version: normalizeDocumentVersion(version) ?? 0,
    };
  }
  if (enabled !== true) {
    return {
      shouldFormat: false,
      reason: "disabled",
      timeoutMs: normalizeTimeoutMs(timeoutMs, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS) ?? DEFAULT_FORMAT_TIMEOUT_MS,
      version: normalizeDocumentVersion(version) ?? 0,
    };
  }
  if (languageSupported !== true) {
    return {
      shouldFormat: false,
      reason: "unsupported_language",
      timeoutMs: normalizeTimeoutMs(timeoutMs, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS) ?? DEFAULT_FORMAT_TIMEOUT_MS,
      version: normalizeDocumentVersion(version) ?? 0,
    };
  }
  const normalizedTimeout = normalizeTimeoutMs(timeoutMs, DEFAULT_FORMAT_TIMEOUT_MS, MAX_FORMAT_TIMEOUT_MS);
  const normalizedVersion = normalizeDocumentVersion(version);
  if (normalizedTimeout === undefined) {
    return {
      shouldFormat: false,
      reason: "invalid_timeout",
      timeoutMs: DEFAULT_FORMAT_TIMEOUT_MS,
      version: normalizedVersion ?? 0,
    };
  }
  if (normalizedVersion === undefined) {
    return {
      shouldFormat: false,
      reason: "invalid_version",
      timeoutMs: normalizedTimeout,
      version: 0,
    };
  }
  if (!lifecycle.isRunning()) {
    return {
      shouldFormat: false,
      reason: "server_not_running",
      timeoutMs: normalizedTimeout,
      version: normalizedVersion,
    };
  }
  return {
    shouldFormat: true,
    reason: "format",
    timeoutMs: normalizedTimeout,
    version: normalizedVersion,
  };
}

export interface LspPosition {
  line: number;
  character: number;
}

export interface LspTextEdit {
  range: { start: LspPosition; end: LspPosition };
  newText: string;
}

export interface EditValidationResult {
  edits: LspTextEdit[];
  rejected: boolean;
}

export interface DocumentBounds {
  lineCount: number;
  /** UTF-16 code-unit length of each line. */
  lineLengths?: number[];
  /** Optional line text used to reject positions that split surrogate pairs. */
  lineTexts?: string[];
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isHighSurrogate(code: number): boolean {
  return code >= 0xd800 && code <= 0xdbff;
}

function isLowSurrogate(code: number): boolean {
  return code >= 0xdc00 && code <= 0xdfff;
}

function splitsSurrogatePair(text: string, character: number): boolean {
  if (character <= 0 || character >= text.length) return false;
  return isHighSurrogate(text.charCodeAt(character - 1)) && isLowSurrogate(text.charCodeAt(character));
}

function isValidLineLength(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

/** Validate document bounds supplied with an edit-validation request. */
export function validateDocumentBounds(bounds: unknown): boolean {
  try {
    return isRecord(bounds) && validateBounds(bounds as unknown as DocumentBounds);
  } catch {
    return false;
  }
}

function validateBounds(bounds: DocumentBounds): boolean {
  if (!Number.isSafeInteger(bounds.lineCount) || bounds.lineCount < 0) return false;
  if (bounds.lineLengths !== undefined) {
    if (!Array.isArray(bounds.lineLengths) || bounds.lineLengths.length !== bounds.lineCount) return false;
    for (const length of bounds.lineLengths) {
      if (!isValidLineLength(length)) return false;
    }
  }
  if (bounds.lineTexts !== undefined) {
    if (!Array.isArray(bounds.lineTexts) || bounds.lineTexts.length !== bounds.lineCount) return false;
    for (let i = 0; i < bounds.lineTexts.length; i += 1) {
      const text = bounds.lineTexts[i];
      if (typeof text !== "string") return false;
      if (bounds.lineLengths !== undefined && bounds.lineLengths[i] !== text.length) return false;
    }
  }
  return true;
}

interface EditBoundsSnapshot {
  lineCount: number;
  lineLengths: number[];
  lineTexts: string[];
}

/**
 * Snapshot and validate bounds once before edit validation so hostile getters
 * cannot pass validation and then mutate values between reads (TOCTOU).
 */
function snapshotEditBounds(bounds: unknown): EditBoundsSnapshot | undefined {
  if (!isRecord(bounds)) return undefined;
  try {
    const lineCount = bounds.lineCount;
    if (typeof lineCount !== "number" || !Number.isSafeInteger(lineCount) || lineCount < 0) return undefined;
    const lineLengths = bounds.lineLengths;
    const lineTexts = bounds.lineTexts;
    if (!Array.isArray(lineLengths) || !Array.isArray(lineTexts)) return undefined;
    if (lineLengths.length !== lineCount || lineTexts.length !== lineCount) return undefined;
    const lengths: number[] = [];
    const texts: string[] = [];
    for (let i = 0; i < lineCount; i += 1) {
      const len = lineLengths[i];
      const text = lineTexts[i];
      if (!isValidLineLength(len) || typeof text !== "string" || text.length !== len) return undefined;
      lengths.push(len);
      texts.push(text);
    }
    return { lineCount, lineLengths: lengths, lineTexts: texts };
  } catch {
    return undefined;
  }
}

function validatePosition(raw: unknown, bounds?: EditBoundsSnapshot): LspPosition | undefined {
  if (!isRecord(raw)) return undefined;
  const line = raw.line;
  const character = raw.character;
  if (typeof line !== "number" || !Number.isSafeInteger(line) || line < 0) return undefined;
  if (typeof character !== "number" || !Number.isSafeInteger(character) || character < 0) return undefined;
  if (bounds !== undefined) {
    if (line >= bounds.lineCount) return undefined;
    const max = bounds.lineLengths[line];
    const text = bounds.lineTexts[line];
    // Fail closed on malformed bounds (NaN/float/negative/string) so a bad
    // line length cannot bypass the UTF-16 character boundary check.
    if (!isValidLineLength(max) || typeof text !== "string" || text.length !== max) return undefined;
    if (character > max) return undefined;
    // Reject positions that would split a UTF-16 surrogate pair (emoji, etc.).
    if (splitsSurrogatePair(text, character)) return undefined;
  }
  return { line, character };
}

function comparePositions(a: LspPosition, b: LspPosition): number {
  if (a.line !== b.line) return a.line < b.line ? -1 : 1;
  if (a.character !== b.character) return a.character < b.character ? -1 : 1;
  return 0;
}

/**
 * Strictly validate an LSP formatting response. Malformed, out-of-document,
 * overlapping, unsorted, or oversized edit payloads are rejected as a whole
 * rather than partially applied.
 *
 * Zero-width edits at the identical position are allowed only when every edit
 * sharing that start position is zero-width; their apply order is defined as
 * strictly the array order returned by the server. A zero-width edit followed
 * by a non-empty edit at the same position is rejected as ambiguous (LSP 3.17
 * does not define whether the insertion precedes or follows the replacement).
 */
export function validateLspTextEdits(raw: unknown, bounds?: DocumentBounds): EditValidationResult {
  try {
    return validateLspTextEditsUnsafe(raw, bounds);
  } catch {
    // Hostile objects with throwing getters or proxies fail closed.
    return { edits: [], rejected: true };
  }
}

function validateLspTextEditsUnsafe(raw: unknown, bounds?: DocumentBounds): EditValidationResult {
  // Validate and snapshot bounds before accepting a null/empty payload:
  // malformed bounds must fail closed even when there are no edits to validate.
  let safeBounds: EditBoundsSnapshot | undefined;
  if (bounds !== undefined) {
    safeBounds = snapshotEditBounds(bounds);
    if (!safeBounds) return { edits: [], rejected: true };
  }
  if (raw === null || raw === undefined) return { edits: [], rejected: false };
  if (!Array.isArray(raw)) return { edits: [], rejected: true };
  if (raw.length > MAX_LSP_EDITS) return { edits: [], rejected: true };

  let totalChars = 0;
  const edits: LspTextEdit[] = [];
  for (const item of raw) {
    if (!isRecord(item)) return { edits: [], rejected: true };
    if (!isRecord(item.range)) return { edits: [], rejected: true };
    const start = validatePosition(item.range.start, safeBounds);
    const end = validatePosition(item.range.end, safeBounds);
    if (!start || !end) return { edits: [], rejected: true };
    if (comparePositions(start, end) > 0) return { edits: [], rejected: true };
    if (typeof item.newText !== "string") return { edits: [], rejected: true };
    if (item.newText.length > MAX_LSP_NEW_TEXT_CHARS) return { edits: [], rejected: true };
    totalChars += item.newText.length;
    if (totalChars > MAX_LSP_TOTAL_NEW_TEXT_CHARS) return { edits: [], rejected: true };
    const previous = edits.length > 0 ? edits[edits.length - 1] : undefined;
    if (previous && comparePositions(start, previous.range.end) < 0) {
      return { edits: [], rejected: true };
    }
    const sameStartAsPrevious =
      previous !== undefined && comparePositions(start, previous.range.start) === 0;
    if (sameStartAsPrevious) {
      const prevEmpty = comparePositions(previous!.range.start, previous!.range.end) === 0;
      const currEmpty = comparePositions(start, end) === 0;
      // LSP 3.17: "text edit ranges must never overlap ... multiple inserts at
      // the same position are allowed." A non-empty edit shares its start point
      // with any other edit starting there, which is ambiguous/overlapping.
      // Only multiple zero-width inserts at the identical position are allowed,
      // and their order is preserved (array order).
      if (!prevEmpty || !currEmpty) {
        return { edits: [], rejected: true };
      }
    }
    edits.push({ range: { start, end }, newText: item.newText });
  }
  return { edits, rejected: false };
}

export class TimeoutError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "TimeoutError";
  }
}

export class CancelledError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "CancelledError";
  }
}

export function withTimeout<T>(
  promise: Promise<T>,
  timeoutMs: number,
  label: string,
  onTimeout?: () => void,
  maxTimeoutMs: number = MAX_FORMAT_TIMEOUT_MS,
  registerAbort?: (abort: (error?: Error) => void) => void,
): Promise<T> {
  const ms =
    normalizeTimeoutMs(timeoutMs, DEFAULT_FORMAT_TIMEOUT_MS, maxTimeoutMs) ?? DEFAULT_FORMAT_TIMEOUT_MS;
  return new Promise<T>((resolve, reject) => {
    let settled = false;
    // Keep the timer referenced so a bare host process cannot exit while a
    // bounded operation is still pending.
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      if (onTimeout) {
        try {
          onTimeout();
        } catch {
          // Timeout cleanup must not mask the timeout error.
        }
      }
      reject(new TimeoutError(`${label} timed out after ${ms}ms`));
    }, ms);
    if (registerAbort) {
      try {
        registerAbort((error?: Error) => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          reject(error ?? new CancelledError(`${label} cancelled`));
        });
      } catch {
        // A failing cancellation registration must not break the timeout bound.
      }
    }
    Promise.resolve(promise).then(
      (value) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve(value);
      },
      (error) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        reject(error);
      },
    );
  });
}
