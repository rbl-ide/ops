// Root smoke runner for the Tree-sitter Redblue component.
// Run with: rb run run_tests.rb
//
// Full suites live in tests/tree-sitter-redblue_test.rbl and
// theorems/tree-sitter-redblue.rbl (run with `rb test <file>` once module
// imports are available to the test runner).  This file stays executable
// under plain `rb run` and checks the hardened invariants end to end.

import TreeSitterRedblue

set src to TreeSitterRedblue.tree([
    TreeSitterRedblue.node(0, "source_file", yes, 0, 8),
    TreeSitterRedblue.node(1, "call", yes, 2, 8),
    TreeSitterRedblue.node(2, "identifier", yes, 2, 5)
])
expect TreeSitterRedblue.tree_valid(src) to be yes
set p to TreeSitterRedblue.both_pattern(TreeSitterRedblue.either_pattern(TreeSitterRedblue.named_pattern("call"), TreeSitterRedblue.named_pattern("identifier")), TreeSitterRedblue.any_pattern())
expect TreeSitterRedblue.captures(p, src) to be [1, 2]

// Malformed spans, tags, duplicate IDs, structural violations and bad UTF-8.
expect TreeSitterRedblue.span_valid(TreeSitterRedblue.node(0, "x", yes, -1, 1)) to be no
expect TreeSitterRedblue.span_valid(TreeSitterRedblue.node(0, "x", yes, 0.5, 1)) to be no
expect TreeSitterRedblue.node_valid(TreeSitterRedblue.node(0, "x", yes, 0, 1e308)) to be no
expect TreeSitterRedblue.pattern_valid({tag: "bogus"}) to be no
expect TreeSitterRedblue.pattern_valid({}) to be no
expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree([
    TreeSitterRedblue.node(0, "call", yes, 0, 4),
    TreeSitterRedblue.node(0, "call", yes, 5, 9)
])) to be no
expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree([
    TreeSitterRedblue.node(0, "parent", yes, 0, 5),
    TreeSitterRedblue.node(1, "child", yes, 2, 9)
])) to be no
expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree([
    TreeSitterRedblue.node(0, "text", yes, 0, 1)
], [195, 40])) to be no
expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree([
    TreeSitterRedblue.node(0, "text", yes, 0, 2)
], "é")) to be yes
expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree([
    TreeSitterRedblue.node(0, "outer", yes, 0, 5),
    TreeSitterRedblue.node(1, "point", yes, 0, 0),
    TreeSitterRedblue.node(2, "dup", yes, 0, 5)
])) to be no
expect TreeSitterRedblue.byte_boundary_ok(0, [256]) to be no
expect TreeSitterRedblue.byte_boundary_ok(0, [195, 40]) to be no

// Constructors and results do not alias caller records.
set n to TreeSitterRedblue.node(0, "call", yes, 0, 4)
set tree_ref to TreeSitterRedblue.tree([n])
set n.id to 99
expect tree_ref.nodes[0].id to be 0
set matched to TreeSitterRedblue.query(TreeSitterRedblue.any_pattern(), tree_ref)
set hit to matched at 0
set hit.id to 42
expect tree_ref.nodes[0].id to be 0

// Adversarial deep patterns fail catchably within the bounded evaluator.
set deep to TreeSitterRedblue.any_pattern()
for each i from 0 to 199
    set deep to TreeSitterRedblue.both_pattern(deep, TreeSitterRedblue.any_pattern())
end
expect TreeSitterRedblue.pattern_valid(deep) to be no
set caught to no
try
    set ignored to TreeSitterRedblue.matches(deep, tree_ref.nodes[0])
catch error
    set caught to yes
end
expect caught to be yes

// Malformed branches rejected even when short-circuited.
set skipped_bad to TreeSitterRedblue.both_pattern(TreeSitterRedblue.named_pattern("absent"), {tag: "bogus"})
expect TreeSitterRedblue.pattern_valid(skipped_bad) to be no
set caught_short to no
try
    set ignored to TreeSitterRedblue.matches(skipped_bad, tree_ref.nodes[0])
catch error
    set caught_short to yes
end
expect caught_short to be yes

// NaN/inf/negative/float/bool ids and spans are rejected (no silent acceptance).
expect TreeSitterRedblue.node_valid(TreeSitterRedblue.node(yes, "x", yes, 0, 1)) to be no
expect TreeSitterRedblue.node_valid(TreeSitterRedblue.node(1.2, "x", yes, 0, 1)) to be no
set nan_val to 0
set inf_val to 0
set nan_caught to no
try
    set nan_val to 0 / 0
catch error
    set nan_caught to yes
end
if nan_caught is no then
    expect TreeSitterRedblue.span_valid(TreeSitterRedblue.node(0, "x", yes, nan_val, 1)) to be no
    expect TreeSitterRedblue.node_valid(TreeSitterRedblue.node(0, "x", yes, nan_val, 1)) to be no
end
set inf_caught to no
try
    set inf_val to 1 / 0
catch error
    set inf_caught to yes
end
if inf_caught is no then
    expect TreeSitterRedblue.span_valid(TreeSitterRedblue.node(0, "x", yes, 0, inf_val)) to be no
    expect TreeSitterRedblue.node_valid(TreeSitterRedblue.node(0, "x", yes, 0, inf_val)) to be no
    expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree([TreeSitterRedblue.node(0, "x", yes, 0, inf_val)])) to be no
end

// Malformed node shapes / missing fields are rejected.
set bad_node to {id: 0, kind: "x", named: yes, start_byte: 0}
expect TreeSitterRedblue.node_valid(bad_node) to be no
set caught_bad_node to no
try
    set ignored to TreeSitterRedblue.matches(TreeSitterRedblue.any_pattern(), bad_node)
catch error
    set caught_bad_node to yes
end
expect caught_bad_node to be yes

// Source bounds/type enforcement.
expect TreeSitterRedblue.tree_valid({nodes: [TreeSitterRedblue.node(0, "x", yes, 0, 4)], source: 3}) to be no
expect TreeSitterRedblue.tree_valid({nodes: [TreeSitterRedblue.node(0, "x", yes, 0, 4)], source: [256]}) to be no
expect TreeSitterRedblue.tree_valid({nodes: [TreeSitterRedblue.node(0, "x", yes, 0, 4)], source: yes}) to be no

// Wrong-typed tags, missing composite fields and oversized trees are refused.
expect TreeSitterRedblue.pattern_valid({tag: 7}) to be no
expect TreeSitterRedblue.pattern_valid({tag: "both", left: TreeSitterRedblue.any_pattern()}) to be no
expect TreeSitterRedblue.node_valid(TreeSitterRedblue.node(yes, "x", yes, 0, 1)) to be no
expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree([7])) to be no
set big_nodes to []
set idx to 0
while idx < 10001
    append("big_nodes", TreeSitterRedblue.node(idx, "x", yes, idx, idx + 1))
    set idx to idx + 1
end
expect TreeSitterRedblue.tree_valid(TreeSitterRedblue.tree(big_nodes)) to be no

say "tree-sitter-redblue smoke checks passed"
