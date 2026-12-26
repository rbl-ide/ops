# AGENTS.md - rbl-ide/ide

Tooling & IDE Track (12-worker parallel orchestrator in `rbl-ide/ops`): LSP 3.17, diagnostics, TextMate/Tree-sitter grammars, VS Code integration.
STRICTLY use `.rbl` for all newly created Redblue files (NEVER create new `.rb` files).
Log any missing core compiler/runtime primitives to `docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md` with `[BLOCKED_BY_CORE]` so `rbops` implements them upstream.
