#!/usr/bin/env bash
# Verifies that the Redblue test runner does not print success or exit 0 on
# failed expectations: a passing control must exit 0 and a deliberately failing
# assertion must exit non-zero. This keeps `print "... tests passed"` from
# masking a broken or silent runner.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if ! command -v rb >/dev/null 2>&1; then
  echo "SKIP: rb runner unavailable; assertion-failure propagation not executable here"
  exit 0
fi

cd "$ROOT"

if ! rb test "$ROOT/fixtures/positive/textmate_positive_fixture.rbl" >/dev/null 2>&1; then
  echo "[FAIL] positive control failed unexpectedly" >&2
  exit 1
fi

if rb test "$ROOT/fixtures/negative/textmate_negative_fixture.rbl" >/dev/null 2>&1; then
  echo "[FAIL] runner reported success on a deliberate assertion failure" >&2
  exit 1
fi

echo "[PASS] runner propagates assertion failures with a non-zero exit"
