#!/usr/bin/env bash
# =============================================================================
# ops-core/verify.sh — Tooling & IDE Verification Gate
# Usage: ops-core/verify.sh <component> [target_repo]
# =============================================================================

set -euo pipefail

TARGET="${1:-all}"
IDE_DIR="${2:-../target-repo}"

echo "=== IDE Delta Gate: $TARGET ==="
[ -d "$IDE_DIR" ] || { echo "[FAIL] Missing ide repo at $IDE_DIR" >&2; exit 2; }
[ -d "$IDE_DIR/$TARGET" ] || { echo "[FAIL] Missing component directory $IDE_DIR/$TARGET" >&2; exit 3; }
echo "[PASS] IDE component '$TARGET' layout check passed."
