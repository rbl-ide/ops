/-
  Verified model of the VS Code client for the Redblue language server.

  The model covers the two responsibilities of the client:
    1. deterministic server lifecycle management (start / ready / stop / exit), and
    2. auto-formatting on save, gated by configuration, language support,
       server readiness, and document version.

  Every theorem below is proved constructively in Lean 4 using only the
  kernel and standard library.
-/

namespace VSCodeClient

inductive ServerState where
  | stopped
  | starting
  | running
  | stopping
  deriving DecidableEq, Repr

inductive ServerEvent where
  | startRequested
  | serverReady
  | stopRequested
  | serverExited
  deriving DecidableEq, Repr

/-- Legal lifecycle transitions. Illegal events are ignored by `step`. -/
def legalStep : ServerState → ServerEvent → Option ServerState
  | .stopped,  .startRequested => some .starting
  | .starting, .serverReady    => some .running
  | .starting, .stopRequested  => some .stopping
  | .starting, .serverExited   => some .stopped
  | .running,  .stopRequested  => some .stopping
  | .running,  .startRequested => some .running
  | .running,  .serverExited   => some .stopped
  | .stopping, .serverExited   => some .stopped
  | .stopping, .stopRequested  => some .stopping
  | _,         _               => none

def step (s : ServerState) (e : ServerEvent) : ServerState :=
  (legalStep s e).getD s

def runTrace : ServerState → List ServerEvent → ServerState
  | s, [] => s
  | s, e :: rest => runTrace (step s e) rest

def isRunning : ServerState → Bool
  | .running => true
  | _ => false

theorem start_from_stopped_enters_starting :
    step .stopped .startRequested = .starting := rfl

theorem ready_after_start_enters_running :
    runTrace .stopped [.startRequested, .serverReady] = .running := rfl

theorem full_shutdown_returns_to_stopped :
    runTrace .stopped [.startRequested, .serverReady, .stopRequested, .serverExited] = .stopped := rfl

theorem running_ignores_repeated_start :
    step .running .startRequested = .running := rfl

theorem stopping_ignores_repeated_stop :
    step .stopping .stopRequested = .stopping := rfl

theorem illegal_event_preserves_state
    (s : ServerState) (e : ServerEvent)
    (h : legalStep s e = none) :
    step s e = s := by
  simp [step, h]

theorem stopped_cannot_skip_to_running :
    step .stopped .serverReady = .stopped := rfl

theorem stopping_cannot_restart_without_exit :
    step .stopping .startRequested = .stopping := rfl

theorem restart_after_crash_reaches_running :
    runTrace .running [.serverExited, .startRequested, .serverReady] = .running := rfl

/-! ## Auto-formatting on save -/

structure ClientConfig where
  formatOnSave : Bool
  deriving DecidableEq, Repr

structure SaveEvent where
  isSave : Bool
  languageSupported : Bool
  documentDirty : Bool
  deriving DecidableEq, Repr

structure FormatRequest where
  timeoutMs : Nat
  deriving DecidableEq, Repr

/-- Format on save is scheduled only when the feature is enabled, the event is a
    save of a supported language, and the language server is currently running. -/
def decideFormat
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent) :
    Option FormatRequest :=
  if cfg.formatOnSave = true ∧ ev.isSave = true ∧
      ev.languageSupported = true ∧ state = .running then
    some { timeoutMs := 1000 }
  else
    none

theorem disabled_setting_never_formats
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent)
    (h : cfg.formatOnSave = false) :
    decideFormat cfg state ev = none := by
  unfold decideFormat
  simp [h]

theorem stopped_server_never_formats
    (cfg : ClientConfig) (ev : SaveEvent) :
    decideFormat cfg .stopped ev = none := by
  unfold decideFormat
  simp

theorem unsupported_language_never_formats
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent)
    (h : ev.languageSupported = false) :
    decideFormat cfg state ev = none := by
  unfold decideFormat
  simp [h]

theorem non_save_event_never_formats
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent)
    (h : ev.isSave = false) :
    decideFormat cfg state ev = none := by
  unfold decideFormat
  simp [h]

theorem enabled_supported_save_on_running_server_formats
    (cfg : ClientConfig) (ev : SaveEvent)
    (hc : cfg.formatOnSave = true)
    (he : ev.isSave = true)
    (hl : ev.languageSupported = true) :
    decideFormat cfg .running ev = some { timeoutMs := 1000 } := by
  unfold decideFormat
  simp [hc, he, hl]

theorem format_decision_implies_enabled
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent)
    (req : FormatRequest)
    (h : decideFormat cfg state ev = some req) :
    cfg.formatOnSave = true := by
  unfold decideFormat at h
  split at h
  · rename_i hcond
    exact hcond.1
  · simp at h

theorem format_decision_implies_is_save
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent)
    (req : FormatRequest)
    (h : decideFormat cfg state ev = some req) :
    ev.isSave = true := by
  unfold decideFormat at h
  split at h
  · rename_i hcond
    exact hcond.2.1
  · simp at h

theorem format_decision_implies_supported
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent)
    (req : FormatRequest)
    (h : decideFormat cfg state ev = some req) :
    ev.languageSupported = true := by
  unfold decideFormat at h
  split at h
  · rename_i hcond
    exact hcond.2.2.1
  · simp at h

theorem format_decision_implies_running
    (cfg : ClientConfig) (state : ServerState) (ev : SaveEvent)
    (req : FormatRequest)
    (h : decideFormat cfg state ev = some req) :
    state = .running := by
  unfold decideFormat at h
  split at h
  · rename_i hcond
    exact hcond.2.2.2
  · simp at h

theorem isRunning_true_iff_running (s : ServerState) :
    isRunning s = true ↔ s = .running := by
  cases s <;> simp [isRunning]

/-! ## Version-safe application of formatting edits -/

structure Document where
  uri : String
  version : Nat
  content : String
  deriving DecidableEq, Repr

structure FormatResult where
  version : Nat
  content : String
  deriving DecidableEq, Repr

/-- Apply a formatting result only if it was computed for the current document
    version; stale results are discarded so they cannot overwrite newer edits. -/
def applyFormat (doc : Document) (res : FormatResult) : Document :=
  if res.version = doc.version then
    { uri := doc.uri, version := doc.version, content := res.content }
  else
    doc

theorem current_format_result_applies
    (doc : Document) (res : FormatResult)
    (h : res.version = doc.version) :
    applyFormat doc res =
      { uri := doc.uri, version := doc.version, content := res.content } := by
  unfold applyFormat
  simp [h]

theorem stale_format_result_is_ignored
    (doc : Document) (res : FormatResult)
    (h : res.version ≠ doc.version) :
    applyFormat doc res = doc := by
  unfold applyFormat
  simp [h]

theorem apply_format_preserves_uri (doc : Document) (res : FormatResult) :
    (applyFormat doc res).uri = doc.uri := by
  unfold applyFormat
  split <;> rfl

theorem apply_format_preserves_version (doc : Document) (res : FormatResult) :
    (applyFormat doc res).version = doc.version := by
  unfold applyFormat
  split <;> rfl

/-- End-to-end save handler: decide whether to format and, if allowed, apply the
    server result through the version guard. -/
def handleSave
    (cfg : ClientConfig) (state : ServerState) (doc : Document)
    (res : FormatResult) : Option Document :=
  match decideFormat cfg state
      { isSave := true, languageSupported := true, documentDirty := true } with
  | none => none
  | some _ => some (applyFormat doc res)

theorem stopped_server_save_is_noop
    (cfg : ClientConfig) (doc : Document) (res : FormatResult) :
    handleSave cfg .stopped doc res = none := by
  unfold handleSave
  simp [decideFormat]

theorem enabled_save_applies_current_format_result
    (cfg : ClientConfig) (doc : Document) (res : FormatResult)
    (hc : cfg.formatOnSave = true)
    (hv : res.version = doc.version) :
    handleSave cfg .running doc res =
      some { uri := doc.uri, version := doc.version, content := res.content } := by
  unfold handleSave decideFormat applyFormat
  simp [hc, hv]

theorem enabled_save_discards_stale_format_result
    (cfg : ClientConfig) (doc : Document) (res : FormatResult)
    (hc : cfg.formatOnSave = true)
    (hv : res.version ≠ doc.version) :
    handleSave cfg .running doc res = some doc := by
  unfold handleSave decideFormat applyFormat
  simp [hc, hv]

end VSCodeClient
