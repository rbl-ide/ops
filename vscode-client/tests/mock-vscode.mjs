const state = {
  config: {},
  workspace: { isTrusted: true },
  saveHandlers: [],
  commands: new Map(),
  createdClients: [],
  startCalls: 0,
  cancelledTokens: 0,
  killedProcesses: 0,
  configInspections: {},
  clientBehavior: {},
  cancellationSourceThrows: false,
};

export function __reset() {
  state.config = {};
  state.workspace = { isTrusted: true };
  state.saveHandlers = [];
  state.commands = new Map();
  state.createdClients = [];
  state.startCalls = 0;
  state.cancelledTokens = 0;
  state.killedProcesses = 0;
  state.configInspections = {};
  state.clientBehavior = {};
  state.cancellationSourceThrows = false;
}
export function __setConfig(cfg) { state.config = { ...cfg }; }
export function __setCancellationSourceThrows(value) { state.cancellationSourceThrows = value === true; }
export function __setConfigInspections(inspections) { state.configInspections = { ...inspections }; }
export function __setWorkspace(ws) {
  // Do not spread: spreading would evaluate hostile getters and also lose them.
  state.workspace = ws;
}
export function __setClientBehavior(b) { state.clientBehavior = { ...b }; }
export function __state() { return state; }

export class Disposable { constructor(fn){ this._fn=fn; } dispose(){ try{ this._fn?.(); }catch{} } }
export class Position { constructor(line, character){ this.line=line; this.character=character; } }
export class Range { constructor(start, end){ this.start=start; this.end=end; } }
export class TextEdit { constructor(range, newText){ this.range=range; this.newText=newText; } }
export class CancellationTokenSource {
  constructor(){
    if (state.cancellationSourceThrows) throw new Error("hostile cancellation source");
    this.cancelled=false; this.token={ isCancellationRequested:false, onCancellationRequested:()=>new Disposable(()=>{}) };
  }
  cancel(){ this.cancelled=true; this.token.isCancellationRequested=true; state.cancelledTokens++; }
  dispose(){}
}

export const workspace = {
  getConfiguration(_section) {
    return {
      get(key, def) { return Object.prototype.hasOwnProperty.call(state.config, key) ? state.config[key] : def; },
      inspect(key) { return Object.prototype.hasOwnProperty.call(state.configInspections, key) ? state.configInspections[key] : undefined; },
    };
  },
  get isTrusted() { return state.workspace.isTrusted; },
  createFileSystemWatcher(_glob) { return new Disposable(()=>{}); },
  onWillSaveTextDocument(handler) { state.saveHandlers.push(handler); return new Disposable(()=>{ state.saveHandlers = state.saveHandlers.filter(h=>h!==handler); }); },
};

export const commands = {
  registerCommand(name, fn) { state.commands.set(name, fn); return new Disposable(()=>{ state.commands.delete(name); }); },
};

export function __makeContext() { return { subscriptions: [] }; }

export function __makeDocument({ languageId, version, lines, uri = "file:///test.rbl" }) {
  const doc = {
    uri: { toString() { return uri; } },
    languageId,
    version,
    lineCount: lines.length,
    isClosed: false,
    lineAt(line) { return { text: lines[line] }; },
  };
  return doc;
}

export function __makeSaveEvent(document) {
  return {
    document,
    waitUntilPromise: undefined,
    waitUntil(p) { this.waitUntilPromise = Promise.resolve(p); },
  };
}

export function __fireWillSave(event) {
  for (const h of [...state.saveHandlers]) h(event);
}

export async function __runCommand(name, ...args) {
  const fn = state.commands.get(name);
  if (!fn) throw new Error(`command not registered: ${name}`);
  return await fn(...args);
}

export function __makeClient(serverOptions, clientOptions) {
  const client = {
    options: clientOptions,
    serverOptions,
    startCount: 0,
    stopCount: 0,
    disposeCount: 0,
    disposed: false,
    nextFormatResult: [],
    _stateListeners: [],
    _exitListeners: [],
    onDidChangeState(listener) { this._stateListeners.push(listener); return new Disposable(()=>{}); },
    onDidExit(listener) { this._exitListeners.push(listener); return new Disposable(()=>{}); },
    async start() { state.startCalls++; this.startCount++; if (state.clientBehavior.failStart) throw new Error("start failed"); if (state.clientBehavior.hangStart) return new Promise(()=>{}); },
    async stop() { this.stopCount++; if (state.clientBehavior.hangStop) return new Promise(()=>{}); if (state.clientBehavior.failStop) throw new Error("stop failed"); },
    dispose() {
      this.disposed = true;
      this.disposeCount += 1;
      if (state.clientBehavior.disposeClearsProcess) this._serverProcess = undefined;
      if (state.clientBehavior.disposeThrows) throw new Error("dispose failed");
    },
    async sendRequest(_method, _params, _token) {
      this.lastRequestToken = _token;
      const r = this.nextFormatResult;
      if (typeof r === 'function') return await r(_method, _params, _token);
      return r;
    },
    __emitExit() {
      for (const l of [...this._exitListeners]) try { l(0); } catch {}
      for (const l of [...this._stateListeners]) try { l({ newState: 1 }); } catch {}
    },
  };
  if (state.clientBehavior.withServerProcess) {
    const processListeners = new Map();
    client._serverProcess = {
      exitCode: null,
      signalCode: null,
      killed: false,
      kill() {
        if (this.killed) return;
        this.killed = true;
        state.killedProcesses += 1;
      },
      once(event, cb) {
        const list = processListeners.get(event) ?? [];
        list.push(cb);
        processListeners.set(event, list);
      },
      __emit(event) {
        const list = processListeners.get(event) ?? [];
        processListeners.delete(event);
        for (const cb of list) {
          try { cb(); } catch {}
        }
      },
    };
  }
  if (state.clientBehavior.throwOnHooks) {
    Object.defineProperty(client, "onDidChangeState", {
      configurable: true,
      get() {
        throw new Error("malicious state hook getter");
      },
    });
    Object.defineProperty(client, "onDidExit", {
      configurable: true,
      get() {
        throw new Error("malicious exit hook getter");
      },
    });
  }
  if (state.clientBehavior.throwOnInitializeResult) {
    Object.defineProperty(client, "initializeResult", {
      configurable: true,
      get() {
        throw new Error("malicious capabilities getter");
      },
    });
  } else {
    client.initializeResult = state.clientBehavior.initializeResult ?? { capabilities: { positionEncoding: "utf-16" } };
  }
  state.createdClients.push(client);
  return client;
}

export default { workspace, commands, Disposable, Position, Range, TextEdit, CancellationTokenSource };
