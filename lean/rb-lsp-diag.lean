/-!
# rb-lsp-diag (ide-002)

Verified model of mapping Redblue compiler diagnostics to LSP 3.17
`textDocument/publishDiagnostics` ranges and remedy tips.

The proof is self-contained in Lean 4 core (no Mathlib, fully proved).
-/

namespace RbLspDiag

/-- Zero-based LSP position. -/
structure Position where
  line : Nat
  character : Nat
deriving DecidableEq, Repr

/-- LSP range with start (inclusive) and stop (exclusive).
The field is named `stop` because `end` is a Lean keyword; serializers emit `"end"`. -/
structure Range where
  start : Position
  stop : Position
deriving DecidableEq, Repr

/-- Compiler error categories known to the remedy catalogue. -/
inductive ErrorCode where
  | missingEnd
  | unknownName
  | typeMismatch
  | unterminatedString
  | duplicateDecl
  | other
deriving DecidableEq, Repr

/-- Remedy tip catalogue: every compiler error kind has actionable guidance. -/
def remedyTip : ErrorCode → String
  | .missingEnd => "Check the highlighted syntax and add the missing delimiter or 'end'."
  | .unknownName => "Declare the name or correct its spelling."
  | .typeMismatch => "Make both operands the same type."
  | .unterminatedString => "Close the string literal with a matching quote."
  | .duplicateDecl => "Rename or remove the duplicate declaration."
  | .other => "Review the highlighted range and apply the compiler's suggested fix."

/-- Every error category has a non-empty remedy tip. -/
theorem remedyTip_nonempty (code : ErrorCode) :
    0 < (remedyTip code).length := by
  cases code <;> decide

/-- Clamp a natural-number column to the end of its source line. -/
def clampColumn (lineLength column : Nat) : Nat :=
  min column lineLength

/-- Exclusive end character for an underline of at least one character on a line.
At the end of a line with a zero-width span, keep the range zero-width so the
range never accidentally crosses into the next line. -/
def underlineEnd (lineLength start span : Nat) : Nat :=
  let s := clampColumn lineLength start
  if s ≥ lineLength then s
  else min lineLength (s + max span 1)

/-- Build a single-line LSP range for a compiler error underline. -/
def underlineRange (line lineLength column span : Nat) : Range :=
  let startColumn := clampColumn lineLength column
  let endColumn := underlineEnd lineLength column span
  {
    start := { line := line, character := startColumn }
    stop := { line := line, character := endColumn }
  }

/-- The underline end is never before the underline start. -/
theorem underlineEnd_ge_start (lineLength start span : Nat) :
    clampColumn lineLength start ≤ underlineEnd lineLength start span := by
  unfold underlineEnd clampColumn
  dsimp only
  split
  · omega
  · omega

/-- The underline never extends beyond the source line length. -/
theorem underlineEnd_le_lineLength (lineLength start span : Nat) :
    underlineEnd lineLength start span ≤ lineLength := by
  unfold underlineEnd clampColumn
  dsimp only
  split
  · omega
  · omega

/-- Every produced underline range is well-formed: start ≤ stop ≤ line length. -/
theorem underlineRange_wellFormed (line lineLength column span : Nat) :
    let r := underlineRange line lineLength column span
    r.start.character ≤ r.stop.character ∧ r.stop.character ≤ lineLength := by
  intro r
  exact ⟨underlineEnd_ge_start lineLength column span,
         underlineEnd_le_lineLength lineLength column span⟩

/-- Producer of the LSP diagnostic payload fields associated with a compiler error. -/
structure Diagnostic where
  range : Range
  severity : Nat
  code : String
  message : String
  remedy : String
deriving DecidableEq, Repr

/-- Build a diagnostic with a non-empty remedy tip from a single-line compiler error. -/
def mkDiagnostic (line lineLength column span : Nat) (severity : Nat)
    (codeText : String) (messageText : String) (code : ErrorCode) : Diagnostic :=
  {
    range := underlineRange line lineLength column span
    severity := severity
    code := codeText
    message := messageText
    remedy := remedyTip code
  }

/-- Mapping preserves well-formed ranges and supplies a non-empty remedy. -/
theorem mkDiagnostic_wellFormed (line lineLength column span severity : Nat)
    (codeText messageText : String) (code : ErrorCode) :
    let d := mkDiagnostic line lineLength column span severity codeText messageText code
    d.range.start.character ≤ d.range.stop.character ∧
      d.range.stop.character ≤ lineLength ∧
      0 < d.remedy.length := by
  intro d
  have hRange := underlineRange_wellFormed line lineLength column span
  have hTip := remedyTip_nonempty code
  exact ⟨hRange.1, hRange.2, hTip⟩

end RbLspDiag
