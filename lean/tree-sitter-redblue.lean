/-!
# Tree-sitter Redblue: syntax tree query model

This file formalises the core query fragment used by the Redblue Tree-sitter
binding.  A syntax tree is represented as a flat list of byte-ranged nodes, as
Tree-sitter exposes it through its cursor/query API.  A query pattern selects
nodes by kind, named/anonymous status, or Boolean combinations thereof.
-/

namespace TreeSitterRedblue

/-- A single Tree-sitter syntax node with a byte span and name status. -/
structure Node where
  id : Nat
  kind : String
  named : Bool
  startByte : Nat
  endByte : Nat
  deriving DecidableEq, Repr

/-- A node is span-valid when its byte range is non-empty or empty but ordered. -/
def Node.valid (n : Node) : Prop := n.startByte ≤ n.endByte

/-- A syntax tree is the list of nodes produced by a Tree-sitter parse. -/
structure Tree where
  nodes : List Node
  deriving DecidableEq, Repr

/-- Every node in the tree has an ordered byte span. -/
def Tree.valid (t : Tree) : Prop := ∀ n, n ∈ t.nodes → n.valid

/-- Node ids are unique, so captures identify exactly one source node. -/
def Tree.idsUnique (t : Tree) : Prop :=
  t.nodes.Pairwise (fun a b => a.id ≠ b.id)

/-- Nodes are listed in non-decreasing start-byte document order. -/
def Tree.documentOrdered (t : Tree) : Prop :=
  t.nodes.Pairwise (fun a b => a.startByte ≤ b.startByte)

/-- Every pair of spans is disjoint or properly nested (no partial crossings). -/
def Tree.spansDisjointOrNested (t : Tree) : Prop :=
  t.nodes.Pairwise (fun a b =>
    a.endByte ≤ b.startByte ∨ b.endByte ≤ a.startByte ∨
      (a.startByte ≤ b.startByte ∧ b.endByte ≤ a.endByte) ∨
      (b.startByte ≤ a.startByte ∧ a.endByte ≤ b.endByte))

/-- All spans stay within the byte length of the backing source document. -/
def Tree.boundedBy (t : Tree) (sourceLength : Nat) : Prop :=
  ∀ n, n ∈ t.nodes → n.endByte ≤ sourceLength

/-- The hardened tree invariant enforced by the Redblue runtime validator. -/
def Tree.wellFormed (t : Tree) : Prop :=
  t.valid ∧ t.idsUnique ∧ t.documentOrdered ∧ t.spansDisjointOrNested

/-- Query patterns supported by the Redblue syntax-tree query binding. -/
inductive Pattern where
  | any
  | named (kind : String)
  | anonymous (kind : String)
  | both (left right : Pattern)
  | either (left right : Pattern)
  deriving DecidableEq, Repr

/-- Decide whether a node satisfies a query pattern. -/
def Pattern.matches : Pattern → Node → Bool
  | .any, _ => true
  | .named k, n => n.named && (n.kind == k)
  | .anonymous k, n => !n.named && (n.kind == k)
  | .both p q, n => p.matches n && q.matches n
  | .either p q, n => p.matches n || q.matches n

/-- Run a query over every node in document order. -/
def query (p : Pattern) (t : Tree) : List Node :=
  t.nodes.filter (fun n => p.matches n)

/-- Capture ids produced by a query in document order. -/
def captures (p : Pattern) (t : Tree) : List Nat :=
  (query p t).map Node.id

/-- Membership characterisation of a query result. -/
theorem mem_query_iff (p : Pattern) (t : Tree) (n : Node) :
    n ∈ query p t ↔ n ∈ t.nodes ∧ p.matches n = true := by
  simp [query, List.mem_filter]

/-- The wildcard query returns every syntax node unchanged. -/
theorem query_any (t : Tree) : query .any t = t.nodes := by
  simp [query, Pattern.matches]

/-- Conjunction queries distribute over sequential filtering. -/
theorem mem_query_both_iff (p q : Pattern) (t : Tree) (n : Node) :
    n ∈ query (.both p q) t ↔ n ∈ query p t ∧ q.matches n = true := by
  simp [query, List.mem_filter, Pattern.matches, Bool.and_eq_true, and_assoc]

/-- Disjunction queries accept nodes matched by either branch. -/
theorem mem_query_either_iff (p q : Pattern) (t : Tree) (n : Node) :
    n ∈ query (.either p q) t ↔
      n ∈ t.nodes ∧ (p.matches n = true ∨ q.matches n = true) := by
  simp [query, List.mem_filter, Pattern.matches, Bool.or_eq_true]

/-- A named-kind query only ever returns named nodes of that exact kind. -/
theorem query_named_sound {k : String} {t : Tree} {n : Node}
    (h : n ∈ query (.named k) t) :
    n.named = true ∧ n.kind = k := by
  have hm := ((mem_query_iff (.named k) t n).mp h).2
  have hb : n.named = true ∧ (n.kind == k) = true := by
    simpa [Pattern.matches, Bool.and_eq_true] using hm
  exact ⟨hb.1, by simpa using hb.2⟩

/-- An anonymous-kind query only ever returns anonymous nodes of that exact kind. -/
theorem query_anonymous_sound {k : String} {t : Tree} {n : Node}
    (h : n ∈ query (.anonymous k) t) :
    n.named = false ∧ n.kind = k := by
  have hm := ((mem_query_iff (.anonymous k) t n).mp h).2
  have hb : (!n.named) = true ∧ (n.kind == k) = true := by
    simpa [Pattern.matches, Bool.and_eq_true] using hm
  exact ⟨by simpa using hb.1, by simpa using hb.2⟩

/-- Query results are always a sub-list (by membership) of the syntax tree. -/
theorem query_nodes_subset (p : Pattern) (t : Tree) (n : Node)
    (h : n ∈ query p t) : n ∈ t.nodes :=
  ((mem_query_iff p t n).mp h).1

/-- Every node returned by a query over a valid tree has an ordered byte span. -/
theorem query_preserves_span_validity (p : Pattern) (t : Tree)
    (ht : t.valid) (n : Node) (hn : n ∈ query p t) : n.valid :=
  ht n (query_nodes_subset p t n hn)

/-- Capture ids are exactly the ids of the matched nodes. -/
theorem mem_captures_iff (p : Pattern) (t : Tree) (i : Nat) :
    i ∈ captures p t ↔ ∃ n, n ∈ query p t ∧ n.id = i := by
  simp [captures, List.mem_map]

/-- The number of captures equals the number of matched nodes. -/
theorem captures_length (p : Pattern) (t : Tree) :
    (captures p t).length = (query p t).length := by
  simp [captures]

/-- Captures cannot invent node ids outside the source tree. -/
theorem captures_are_tree_nodes (p : Pattern) (t : Tree) (i : Nat)
    (h : i ∈ captures p t) : ∃ n, n ∈ t.nodes ∧ n.id = i := by
  rcases (mem_captures_iff p t i).mp h with ⟨n, hn, rfl⟩
  exact ⟨n, query_nodes_subset p t n hn, rfl⟩

/-- Querying a valid tree with a conjunction preserves validity. -/
theorem query_both_valid (p q : Pattern) (t : Tree)
    (ht : t.valid) (n : Node) (hn : n ∈ query (.both p q) t) : n.valid :=
  query_preserves_span_validity (.both p q) t ht n hn

end TreeSitterRedblue
