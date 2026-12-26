import * as vscode from "vscode";
import { LanguageClient, LanguageClientOptions, ServerOptions } from "vscode-languageclient/node";
import {
  DEFAULT_FORMAT_TIMEOUT_MS,
  DEFAULT_START_TIMEOUT_MS,
  DEFAULT_STOP_TIMEOUT_MS,
  MAX_CONCURRENT_FORMATTING_REQUESTS,
  MAX_FORMAT_TIMEOUT_MS,
  MAX_START_TIMEOUT_MS,
  MAX_STOP_TIMEOUT_MS,
  PINNED_POSITION_ENCODING,
  SUPPORTED_LANGUAGES,
  CancelledError,
  ServerLifecycle,
  assertMachineScopedConfig,
  canStartFormatting,
  decideFormatOnSave,
  isSupportedLanguage,
  isTrustedWorkspace,
  normalizeTimeoutMs,
  validateDocumentBounds,
  validateLspTextEdits,
  validateServerConfig,
  validateServerPositionEncoding,
  withTimeout,
} from "./logic";

export {
  DEFAULT_FORMAT_TIMEOUT_MS,
  DEFAULT_START_TIMEOUT_MS,
  DEFAULT_STOP_TIMEOUT_MS,
  MAX_CONCURRENT_FORMATTING_REQUESTS,
  MAX_FORMAT_TIMEOUT_MS,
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
} from "./logic";
export type {
  DocumentBounds,
  EditValidationResult,
  FormatDecision,
  LspPosition,
  LspTextEdit,
  PositionEncoding,
  ServerEvent,
  ServerSnapshot,
  ServerState,
  ValidatedServerConfig,
} from "./logic";

interface ActiveServer {
  client: LanguageClient;
  resources: vscode.Disposable[];
  finalized: boolean;
  pending: Set<() => void>;
}

let lifecycle: ServerLifecycle | undefined;
let activeServer: ActiveServer | undefined;
// Serializes start/stop/restart so concurrent calls cannot leak clients or
// overwrite the active server reference.
let operationQueue: Promise<void> = Promise.resolve();
let extensionDisposed = false;

function enqueue<T>(operation: () => Promise<T>): Promise<T> {
  const result = operationQueue.then(operation, operation);
  operationQueue = result.then(
    () => undefined,
    () => undefined,
  );
  return result;
}

function disposeResource(resource: vscode.Disposable): void {
  try {
    resource.dispose();
  } catch {
    // Ignore disposal errors; we are already tearing down.
  }
}

function cancelPending(server: ActiveServer): void {
  for (const cancel of Array.from(server.pending)) {
    try {
      cancel();
    } catch {
      // Cancellation is best-effort during teardown.
    }
  }
  server.pending.clear();
}

function disposeClient(client: LanguageClient): void {
  // Snapshot the process handle before dispose so a client implementation
  // that clears `_serverProcess` during disposal cannot hide a live child.
  const processRef = getServerProcessRef(client);
  try {
    (client as unknown as { dispose?: () => void }).dispose?.();
  } catch {
    // Ignore client disposal failures.
  }
  try {
    const ref = processRef ?? getServerProcessRef(client);
    if (
      ref &&
      typeof ref.kill === "function" &&
      ref.killed !== true &&
      ref.exitCode == null &&
      ref.signalCode == null
    ) {
      ref.kill();
    }
  } catch {
    // Ignore forced process cleanup failures.
  }
}

/** Idempotently tear down a server instance and record its exit. */
function finalizeServer(server: ActiveServer): void {
  if (server.finalized) return;
  server.finalized = true;
  if (activeServer === server) activeServer = undefined;
  cancelPending(server);
  for (const resource of server.resources) disposeResource(resource);
  server.resources.length = 0;
  disposeClient(server.client);
  if (lifecycle) lifecycle.handle("serverExited");
}

function reportError(message: string, error: unknown): void {
  const detail = error instanceof Error ? error.message : String(error);
  console.error(`[redblue] ${message}: ${detail}`);
}

function readConfig(): vscode.WorkspaceConfiguration {
  return vscode.workspace.getConfiguration("redblue");
}

/**
 * Read a timeout setting accepting both the manifest key (`server.*`) and the
 * legacy unscoped key used by older configurations. Explicit invalid values
 * are preserved so validation fails closed instead of silently falling back.
 */
function readScopedSetting(
  config: vscode.WorkspaceConfiguration,
  primaryKey: string,
  legacyKey: string,
  fallback: number,
): unknown {
  const primary = config.get<unknown>(primaryKey, undefined);
  if (primary !== undefined) return primary;
  return config.get<unknown>(legacyKey, fallback);
}

function readServerCapabilities(client: LanguageClient): unknown {
  try {
    const api = client as unknown as {
      initializeResult?: { capabilities?: unknown };
      _initializeResult?: { capabilities?: unknown };
      serverCapabilities?: unknown;
    };
    return api.initializeResult?.capabilities ?? api._initializeResult?.capabilities ?? api.serverCapabilities;
  } catch {
    // A hostile capability accessor must fail closed, not look like an absent
    // capability set (which would default to UTF-16 and be accepted).
    return false;
  }
}

function getServerProcessRef(client: LanguageClient):
  | {
      exitCode?: number | null;
      signalCode?: string | null;
      killed?: boolean;
      kill?: () => unknown;
      once?: (event: string, cb: () => void) => void;
    }
  | undefined {
  try {
    return (
      client as unknown as {
        _serverProcess?: {
          exitCode?: number | null;
          signalCode?: string | null;
          killed?: boolean;
          kill?: () => unknown;
          once?: (event: string, cb: () => void) => void;
        };
      }
    )._serverProcess;
  } catch {
    return undefined;
  }
}

async function startServer(context: vscode.ExtensionContext): Promise<void> {
  if (extensionDisposed) throw new Error("Redblue extension has been disposed");
  if (activeServer && !activeServer.finalized) return;
  if (activeServer && activeServer.finalized) activeServer = undefined;
  if (!lifecycle) lifecycle = new ServerLifecycle();

  // Never spawn a machine-scoped executable unless workspace trust is explicit.
  if (!isTrustedWorkspace(vscode.workspace)) {
    throw new Error("Redblue language server cannot start in an untrusted workspace");
  }

  const config = readConfig();
  for (const key of ["server.path", "server.args", "server.startTimeoutMs", "server.stopTimeoutMs"]) {
    assertMachineScopedConfig(config, key);
  }
  for (const key of ["startTimeoutMs", "stopTimeoutMs"]) {
    assertMachineScopedConfig(config, key);
  }
  const startTimeoutRaw = readScopedSetting(
    config,
    "server.startTimeoutMs",
    "startTimeoutMs",
    DEFAULT_START_TIMEOUT_MS,
  );
  const stopTimeoutRaw = readScopedSetting(
    config,
    "server.stopTimeoutMs",
    "stopTimeoutMs",
    DEFAULT_STOP_TIMEOUT_MS,
  );
  const validated = validateServerConfig(
    config.get<unknown>("server.path", "rb"),
    config.get<unknown>("server.args", ["lsp"]),
    startTimeoutRaw,
    stopTimeoutRaw,
  );

  const serverOptions = {
    command: validated.command,
    args: validated.args,
    options: { shell: false, windowsHide: true },
  } as ServerOptions;

  lifecycle.handle("startRequested");
  let watcher: vscode.Disposable | undefined;
  let client: LanguageClient;
  let server: ActiveServer;
  try {
    const fileWatcher = vscode.workspace.createFileSystemWatcher("**/*.{rbl,redblue}");
    watcher = fileWatcher;
    const documentSelector = SUPPORTED_LANGUAGES.flatMap((language) => [
      { scheme: "file", language },
      { scheme: "untitled", language },
    ]);
    const clientOptions = {
      documentSelector,
      synchronize: { fileEvents: fileWatcher },
      // Pin LSP 3.17 position encoding to UTF-16 (VS Code's native encoding).
      positionEncoding: PINNED_POSITION_ENCODING,
      middleware: {
        initialize: async (params: any, next: (p: any) => Promise<any>) => {
          // Build a fresh request instead of mutating potentially frozen or
          // hostile containers supplied by the host.
          const pinned = [PINNED_POSITION_ENCODING];
          let safeParams: Record<string, any> = {
            capabilities: { general: { positionEncodings: pinned } },
          };
          try {
            if (params && typeof params === "object" && !Array.isArray(params)) {
              safeParams = { ...params };
            }
            const rawCapabilities = safeParams.capabilities;
            const capabilities =
              rawCapabilities && typeof rawCapabilities === "object" && !Array.isArray(rawCapabilities)
                ? { ...rawCapabilities }
                : {};
            const rawGeneral = capabilities.general;
            const general =
              rawGeneral && typeof rawGeneral === "object" && !Array.isArray(rawGeneral)
                ? { ...rawGeneral }
                : {};
            general.positionEncodings = pinned;
            general.positionEncoding = PINNED_POSITION_ENCODING;
            capabilities.general = general;
            safeParams.capabilities = capabilities;
          } catch {
            safeParams = {
              capabilities: { general: { positionEncodings: pinned } },
            };
          }
          return next(safeParams);
        },
      },
    } as LanguageClientOptions;

    client = new LanguageClient(
      "redblue",
      "Redblue Language Server",
      serverOptions,
      clientOptions,
    );
    server = { client, resources: [fileWatcher], finalized: false, pending: new Set() };
  } catch (error) {
    if (watcher) disposeResource(watcher);
    lifecycle.handle("serverExited");
    throw error;
  }
  activeServer = server;
  const handleClientExit = () => {
    finalizeServer(server);
  };

  // Wire state/process exit notifications so a crashed server is observed
  // immediately and lifecycle.isRunning() becomes false. Property access on a
  // hostile client may throw, so every hook lookup fails closed independently.
  const eventApi = client as unknown as {
    onDidChangeState?: (listener: (event: unknown) => void) => vscode.Disposable;
    onDidExit?: (listener: (...args: unknown[]) => void) => vscode.Disposable;
  };
  try {
    const registerStateHook = eventApi.onDidChangeState;
    if (typeof registerStateHook === "function") {
      const listener = registerStateHook.call(eventApi, (event) => {
        const state =
          typeof event === "number"
            ? event
            : event && typeof event === "object"
              ? (event as { newState?: unknown }).newState
              : undefined;
        // vscode-languageclient State.Stopped === 1
        if (state === 1) handleClientExit();
      });
      if (listener && typeof listener.dispose === "function") server.resources.push(listener);
    }
  } catch {
    // Older/newer client versions may not expose this hook; fall back to
    // start/stop failures and process exit handling below.
  }
  try {
    const registerExitHook = eventApi.onDidExit;
    if (typeof registerExitHook === "function") {
      const listener = registerExitHook.call(eventApi, () => handleClientExit());
      if (listener && typeof listener.dispose === "function") server.resources.push(listener);
    }
  } catch {
    // Optional hook.
  }

  const startPromise = Promise.resolve().then(() => client.start());
  try {
    await withTimeout(startPromise, validated.startTimeoutMs, "server start", undefined, MAX_START_TIMEOUT_MS);
  } catch (error) {
    // Bounded best-effort teardown of a partially started client.
    try {
      await withTimeout(Promise.resolve().then(() => client.stop()), Math.min(validated.stopTimeoutMs, 1000), "server cleanup");
    } catch {
      // finalizeServer deterministically disposes the client and kills the process.
    }
    finalizeServer(server);
    throw error;
  }

  if (server.finalized || activeServer !== server) {
    finalizeServer(server);
    throw new Error("Redblue language server exited during startup");
  }

  // Reject servers that negotiated a non-UTF-16 position encoding.
  if (!validateServerPositionEncoding(readServerCapabilities(client))) {
    try {
      await withTimeout(Promise.resolve().then(() => client.stop()), Math.min(validated.stopTimeoutMs, 1000), "server cleanup");
    } catch {
      // finalizeServer performs forced cleanup.
    }
    finalizeServer(server);
    throw new Error("Redblue language server negotiated an unsupported position encoding");
  }

  try {
    const processRef = (client as unknown as { _serverProcess?: { once?: (event: string, cb: () => void) => void; exitCode?: number | null } })
      ._serverProcess;
    if (processRef && typeof processRef.once === "function") {
      processRef.once("exit", handleClientExit);
      processRef.once("error", handleClientExit);
    }
  } catch {
    // Best-effort process hook.
  }

  lifecycle.handle("serverReady");
  if (server.finalized || activeServer !== server) {
    finalizeServer(server);
    throw new Error("Redblue language server exited during startup");
  }
}

async function stopServer(): Promise<void> {
  if (lifecycle) lifecycle.handle("stopRequested");
  const server = activeServer;
  if (!server) {
    if (lifecycle) lifecycle.handle("serverExited");
    return;
  }

  cancelPending(server);

  let stopTimeoutMs = DEFAULT_STOP_TIMEOUT_MS;
  try {
    const config = readConfig();
    assertMachineScopedConfig(config, "server.stopTimeoutMs");
    assertMachineScopedConfig(config, "stopTimeoutMs");
    stopTimeoutMs =
      normalizeTimeoutMs(
        readScopedSetting(config, "server.stopTimeoutMs", "stopTimeoutMs", DEFAULT_STOP_TIMEOUT_MS),
        DEFAULT_STOP_TIMEOUT_MS,
        MAX_STOP_TIMEOUT_MS,
      ) ?? DEFAULT_STOP_TIMEOUT_MS;
  } catch {
    // Ignore workspace-scoped stop timeout overrides.
  }

  try {
    await withTimeout(
      Promise.resolve().then(() => server.client.stop()),
      stopTimeoutMs,
      "server stop",
      undefined,
      MAX_STOP_TIMEOUT_MS,
    );
  } catch (error) {
    reportError("server stop failed", error);
  } finally {
    finalizeServer(server);
  }
}

function runFormatting(
  server: ActiveServer,
  document: vscode.TextDocument,
  version: number,
  timeoutMs: number,
  generation: number,
): Promise<vscode.TextEdit[]> {
  return (async () => {
    let cts: vscode.CancellationTokenSource | undefined;
    try {
      cts = typeof vscode.CancellationTokenSource === "function" ? new vscode.CancellationTokenSource() : undefined;
    } catch {
      cts = undefined;
    }
    let cancelled = false;
    let abortRequest: ((error?: Error) => void) | undefined;
    const cancel = () => {
      if (cancelled) return;
      cancelled = true;
      try {
        cts?.cancel();
      } catch {
        // Ignore cancellation failures.
      }
      try {
        abortRequest?.(new CancelledError("formatting request cancelled"));
      } catch {
        // Ignore abort failures.
      }
    };
    server.pending.add(cancel);
    try {
      const raw = await withTimeout(
        Promise.resolve().then(() =>
          server.client.sendRequest<unknown>(
            "textDocument/formatting",
            {
              textDocument: { uri: document.uri.toString() },
              options: { tabSize: 4, insertSpaces: true },
            },
            cts?.token,
          ),
        ),
        timeoutMs,
        "formatting request",
        cancel,
        MAX_FORMAT_TIMEOUT_MS,
        (abort) => {
          abortRequest = abort;
        },
      );

      // Discard results if the server, lifecycle generation, or document
      // changed while the request was in flight.
      if (!lifecycle || !lifecycle.isRunning()) return [];
      if (lifecycle.state.generation !== generation) return [];
      if (server.finalized || activeServer !== server) return [];
      if (document.isClosed || document.version !== version) return [];

      const lineCount = document.lineCount;
      if (!Number.isSafeInteger(lineCount) || lineCount < 0) return [];
      const bounds = {
        lineCount,
        lineLengths: [] as number[],
        lineTexts: [] as string[],
      };
      try {
        for (let line = 0; line < lineCount; line += 1) {
          const lineObj = document.lineAt(line);
          const text = lineObj?.text;
          if (typeof text !== "string") return [];
          bounds.lineTexts.push(text);
          bounds.lineLengths.push(text.length);
        }
      } catch {
        return [];
      }
      // Re-check after reading document lines: hostile accessors may have
      // mutated the document or triggered disposal during the synchronous walk.
      if (!lifecycle || !lifecycle.isRunning()) return [];
      if (lifecycle.state.generation !== generation) return [];
      if (server.finalized || activeServer !== server) return [];
      if (document.isClosed || document.version !== version) return [];
      if (!validateDocumentBounds(bounds)) return [];
      // Re-check the negotiated encoding before applying edits: a server that
      // mutates its capabilities mid-flight (or a hostile capability getter)
      // must never have UTF-8/UTF-32 positions interpreted as UTF-16.
      if (validateServerPositionEncoding(readServerCapabilities(server.client)) !== PINNED_POSITION_ENCODING) {
        return [];
      }
      const validation = validateLspTextEdits(raw, bounds);
      if (validation.rejected) {
        console.warn("[redblue] rejected malformed formatting edits from language server");
        return [];
      }
      return validation.edits.map(
        (edit) =>
          new vscode.TextEdit(
            new vscode.Range(
              new vscode.Position(edit.range.start.line, edit.range.start.character),
              new vscode.Position(edit.range.end.line, edit.range.end.character),
            ),
            edit.newText,
          ),
      );
    } catch {
      // Timeouts, request errors, crashes, and disposal during formatting
      // resolve to no edits instead of failing the save.
      return [];
    } finally {
      server.pending.delete(cancel);
      try {
        cts?.dispose();
      } catch {
        // Ignore token source disposal failures.
      }
    }
  })();
}

export async function activate(context: vscode.ExtensionContext): Promise<void> {
  extensionDisposed = false;
  lifecycle = new ServerLifecycle();

  const saveDisposable = vscode.workspace.onWillSaveTextDocument((event) => {
    try {
      const server = activeServer;
      if (!server || !lifecycle || server.finalized) return;
      const config = readConfig();
      const enabled = config.get<unknown>("formatOnSave", true);
      const timeoutMs = config.get<unknown>("formatTimeoutMs", DEFAULT_FORMAT_TIMEOUT_MS);
      const supported = isSupportedLanguage(event.document.languageId);
      const version = event.document.version;
      const decision = decideFormatOnSave(
        enabled === true,
        supported,
        lifecycle,
        true,
        timeoutMs as number,
        version,
      );
      if (!decision.shouldFormat) return;
      // Bound concurrent in-flight LSP requests so a slow server cannot accumulate
      // unlimited pending promises, cancellation tokens, and listeners.
      if (!canStartFormatting(server.pending.size)) return;

      const generation = lifecycle.state.generation;
      const editPromise = runFormatting(server, event.document, decision.version, decision.timeoutMs, generation);
      event.waitUntil(editPromise);
    } catch {
      // Hostile or malformed save events fail closed without throwing.
    }
  });
  context.subscriptions.push(saveDisposable);

  const restartDisposable = vscode.commands.registerCommand("redblue.restartServer", async () => {
    return enqueue(async () => {
      await stopServer();
      try {
        await startServer(context);
      } catch (error) {
        reportError("server restart failed", error);
      }
    });
  });
  context.subscriptions.push(restartDisposable);
  context.subscriptions.push({
    dispose: () => {
      extensionDisposed = true;
      void enqueue(() => stopServer()).catch(() => undefined);
    },
  });

  try {
    await enqueue(() => startServer(context));
  } catch (error) {
    // Keep activation alive so save/restart handlers remain usable.
    reportError("server start failed", error);
  }
}

export async function deactivate(): Promise<void> {
  extensionDisposed = true;
  await enqueue(() => stopServer());
  if (lifecycle) lifecycle.handle("serverExited");
}

/** Test-only reset of module-level state. */
export function __resetForTests(): void {
  lifecycle = undefined;
  activeServer = undefined;
  operationQueue = Promise.resolve();
  extensionDisposed = false;
}
