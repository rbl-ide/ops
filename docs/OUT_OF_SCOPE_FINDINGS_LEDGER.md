# Out-of-Scope Findings & Upstream Core Blockers Ledger

Entries logged here follow `AGENTS.md` Section "Out-of-Scope Findings & Defect Protocol"
and `docs/FUTURE_ROADMAP_AND_DEFERRED.md` Section 31.1 (`[BLOCKED_BY_CORE]` / `[COMPILER_REGRESSION]`).

| ID | Status | Target Component | Summary | Reproduction Snippet | Upstream Link |
|---|---|---|---|---|---|
| IDE-002-RT-001 | `[BLOCKED_BY_CORE]` | `rb-lsp-diag` (RBL runtime string/`json_parse` ownership) | With `rb_lsp_diag_theorems` imported, holding `json_parse(publish_notification_json(...))` while calling `publish_raw_json(...)` in the same test scope mutates the earlier parsed record into a list. Workaround in tests: assert on each parsed notification before calling the next `publish_*_json`/`json_parse`. | `import rb_lsp_diag` + `import rb_lsp_diag_theorems`; `set parsed to json_parse(rb_lsp_diag.publish_notification_json("file:///tmp/v.rbl", errors, "oops", -1))`; `set raw_encoded to rb_lsp_diag.publish_raw_json("file:///tmp/v.rbl", raw, "oops", -1)`; `type_of(parsed)` changes from `"record"` to `"list"`. | Upstream core runtime / GC ownership of `json_parse` and string results |
