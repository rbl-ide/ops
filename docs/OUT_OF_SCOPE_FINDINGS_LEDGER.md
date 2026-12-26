# Out-of-Scope Findings & Upstream Core Blockers Ledger

Entries logged here follow `AGENTS.md` Section "Out-of-Scope Findings & Defect Protocol"
and `docs/FUTURE_ROADMAP_AND_DEFERRED.md` Section 31.1 (`[BLOCKED_BY_CORE]` / `[COMPILER_REGRESSION]`).

| ID | Status | Target Component | Summary | Reproduction Snippet | Upstream Link |
|---|---|---|---|---|---|
| IDE-003-CORE-001 | `[BLOCKED_BY_CORE]` | rb test analyzer | `rb test <file>` reports `AnalyzerError: Unknown variable '<module>'` for files using `import <module>`, even though `rb run` resolves local `.rbl` modules; imported-module suites cannot be executed directly by the test runner. | `import textmate` + `test "probe"` / `expect textmate.is_keyword("set") to be yes` -> `AnalyzerError: Unknown variable 'textmate'` | upstream `rbops` |
