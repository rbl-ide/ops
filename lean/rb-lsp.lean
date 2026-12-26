/-!
# rb-lsp — Verified LSP 3.17 lifecycle and document-sync model

This file proves the core safety properties of the `rb-lsp` JSON-RPC daemon:

* `initialize` moves an uninitialized server to the `initialized` state.
* `shutdown` moves an initialized server to the `shutdown` state.
* `textDocument/didOpen` is only accepted while initialized and stores the
  opened document (URI, version, text).
* `textDocument/didChange` is only accepted while initialized and updates the
  existing document's version and text while preserving its URI.
* Once `shutdown` has been observed, every further message is a no-op.

The Redblue implementation in `modules/rb-lsp.rbl` mirrors these definitions.
-/

namespace RbLsp

inductive ServerState where
  | uninitialized
  | initialized
  | shutdown
  deriving Repr, DecidableEq

inductive Message where
  | initialize
  | shutdown
  | didOpen (uri : String) (version : Nat) (text : String)
  | didChange (uri : String) (version : Nat) (text : String)
  deriving Repr

structure Document where
  uri : String
  version : Nat
  text : String
  deriving Repr, DecidableEq

structure Server where
  state : ServerState
  documents : List Document
  deriving Repr

/-- Find a document by URI, returning the first match. -/
def lookupDoc (uri : String) : List Document → Option Document
  | [] => none
  | d :: ds => if d.uri = uri then some d else lookupDoc uri ds

/-- Insert or replace a document keyed by URI. -/
def upsertDoc (d : Document) : List Document → List Document
  | [] => [d]
  | x :: xs =>
      if x.uri = d.uri then d :: xs else x :: upsertDoc d xs

/-- Update an existing document in place, leaving the list untouched if absent. -/
def changeDoc (uri : String) (version : Nat) (text : String) :
    List Document → List Document
  | [] => []
  | d :: ds =>
      if d.uri = uri then
        { d with version := version, text := text } :: ds
      else
        d :: changeDoc uri version text ds

/-- Handle one LSP message. -/
def handle (s : Server) : Message → Server
  | .initialize =>
      if s.state = ServerState.uninitialized then
        { s with state := ServerState.initialized }
      else s
  | .shutdown =>
      if s.state = ServerState.initialized then
        { s with state := ServerState.shutdown }
      else s
  | .didOpen uri version text =>
      if s.state = ServerState.initialized then
        { s with documents := upsertDoc { uri := uri, version := version, text := text } s.documents }
      else s
  | .didChange uri version text =>
      if s.state = ServerState.initialized then
        { s with documents := changeDoc uri version text s.documents }
      else s

theorem initialize_sets_state (s : Server)
    (h : s.state = ServerState.uninitialized) :
    (handle s .initialize).state = ServerState.initialized := by
  simp [handle, h]

theorem initialize_preserves_documents (s : Server)
    (h : s.state = ServerState.uninitialized) :
    (handle s .initialize).documents = s.documents := by
  simp [handle, h]

theorem initialize_already_initialized (s : Server)
    (h : s.state = ServerState.initialized) :
    handle s .initialize = s := by
  simp [handle, h]

theorem shutdown_sets_state (s : Server)
    (h : s.state = ServerState.initialized) :
    (handle s .shutdown).state = ServerState.shutdown := by
  simp [handle, h]

theorem shutdown_preserves_documents (s : Server)
    (h : s.state = ServerState.initialized) :
    (handle s .shutdown).documents = s.documents := by
  simp [handle, h]

theorem didOpen_requires_initialized (s : Server)
    (h : s.state ≠ ServerState.initialized) (uri : String) (version : Nat) (text : String) :
    handle s (.didOpen uri version text) = s := by
  simp [handle, h]

theorem lookup_upsert_same (uri : String) (version : Nat) (text : String)
    (docs : List Document) :
    lookupDoc uri (upsertDoc { uri := uri, version := version, text := text } docs) =
      some { uri := uri, version := version, text := text } := by
  induction docs with
  | nil => simp [upsertDoc, lookupDoc]
  | cons d ds ih =>
      by_cases hd : d.uri = uri
      · simp [upsertDoc, lookupDoc, hd]
      · simp [upsertDoc, lookupDoc, hd, ih]

theorem didOpen_sets_document (s : Server)
    (h : s.state = ServerState.initialized) (uri : String) (version : Nat) (text : String) :
    (handle s (.didOpen uri version text)).state = ServerState.initialized ∧
    lookupDoc uri (handle s (.didOpen uri version text)).documents =
      some { uri := uri, version := version, text := text } := by
  constructor
  · simp [handle, h]
  · simp [handle, h, lookup_upsert_same]

theorem didChange_requires_initialized (s : Server)
    (h : s.state ≠ ServerState.initialized) (uri : String) (version : Nat) (text : String) :
    handle s (.didChange uri version text) = s := by
  simp [handle, h]

theorem lookup_change_same (uri : String) (version : Nat) (text : String)
    (docs : List Document) :
    lookupDoc uri (changeDoc uri version text docs) =
      (lookupDoc uri docs).map (fun d => { d with version := version, text := text }) := by
  induction docs with
  | nil => simp [changeDoc, lookupDoc]
  | cons d ds ih =>
      by_cases hd : d.uri = uri
      · simp [changeDoc, lookupDoc, hd]
      · simp [changeDoc, lookupDoc, hd, ih]

theorem didChange_updates_existing_document (s : Server)
    (h : s.state = ServerState.initialized) (uri : String) (version : Nat) (text : String)
    (old : Document) (hlook : lookupDoc uri s.documents = some old) :
    (handle s (.didChange uri version text)).state = ServerState.initialized ∧
    lookupDoc uri (handle s (.didChange uri version text)).documents =
      some { old with version := version, text := text } := by
  constructor
  · simp [handle, h]
  · simp [handle, h, lookup_change_same, hlook]

theorem handle_from_shutdown (s : Server) (m : Message)
    (h : s.state = ServerState.shutdown) :
    handle s m = s := by
  cases m <;> simp [handle, h]

theorem shutdown_is_absorbing (s : Server) (m1 m2 : Message)
    (h : (handle s m1).state = ServerState.shutdown) :
    handle (handle s m1) m2 = handle s m1 :=
  handle_from_shutdown (handle s m1) m2 h

end RbLsp
