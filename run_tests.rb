// rb-lsp acceptance test runner: exercises the Lean theorem mirror and the
// LSP integration/boundary suite through real Redblue assertions.
import rb_lsp as Lsp
import rb_lsp_theorems as Theorems
import rb_lsp_test as Tests

expect Theorems.verify_lean_theorems() to be yes
expect Tests.run_lsp_tests() to be yes
print("rb-lsp verification passed")
