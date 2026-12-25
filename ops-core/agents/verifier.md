# Redblue Ecosystem Verifier Agent

Final automated gate verifier before a phase commit lands on `main`.

**Be fast.** Run the gate commands directly; do not read the whole tree and do not narrate.

## Checklist
1. `ops-core/verify.sh <target> <repo_path>` exits with code `0`.
2. Zero UTF-8 BOMs in `.json`, `.rbl`, `.rb`, `.sh`, or `.yml` files.
3. All `rb test` / `rb run` assertions execute and pass cleanly.
4. For package tracks: atomic lease cleaned and package registered cleanly in `authorss81/rb-pkg` when cross-repo auth is active.
