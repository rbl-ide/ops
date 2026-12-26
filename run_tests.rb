import rb_lsp_diag
import rb_lsp_diag_theorems

test "maps a single-line compiler error to a 0-based LSP range"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "to bad(x)\n  give x +\nend"
  set errors to [
    { line: 2, column: 10, length: 1, code: "RB001", severity: "error", message: "Unexpected token", hint: "" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  expect length(diagnostics) to be 1
  set d to diagnostics[0]
  expect d.range.start.line to be 1
  expect d.range.start.character to be 9
  expect d.range.finish.line to be 1
  expect d.range.finish.character to be 10
  expect d.severity to be 1
  expect d.code to be "RB001"
  expect d.source to be "redblue"
end

test "zero-length spans underline at least one character"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "set x to 1"
  set errors to [
    { line: 1, column: 1, length: 0, code: "RB002", severity: "error", message: "Unknown variable", hint: "" }
  ]
  set d to rb_lsp_diag.map_compiler_errors(errors, src)[0]
  expect d.range.start.character to be 0
  expect d.range.finish.character to be 1
end

test "range end clamps to line length and never crosses newline"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "abc\nnext"
  set errors to [
    { line: 1, column: 2, length: 99, code: "RB003", severity: "error", message: "Type mismatch", hint: "" }
  ]
  set d to rb_lsp_diag.map_compiler_errors(errors, src)[0]
  expect d.range.start.line to be 0
  expect d.range.start.character to be 1
  expect d.range.finish.line to be 0
  expect d.range.finish.character to be 3
end

test "span clips to end of line and never leaks into next line"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "alpha\nbeta"
  set errors to [
    { line: 1, column: 4, length: 5, code: "RB004", severity: "error", message: "Unterminated string", hint: "" }
  ]
  set d to rb_lsp_diag.map_compiler_errors(errors, src)[0]
  expect d.range.start.line to be 0
  expect d.range.start.character to be 3
  expect d.range.finish.line to be 0
  expect d.range.finish.character to be 5
end

test "remedy tips are attached for known codes and fallback messages"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "oops"
  set errors to [
    { line: 1, column: 1, length: 4, code: "RB002", severity: "error", message: "Unknown variable x", hint: "" },
    { line: 1, column: 1, length: 4, code: "CUSTOM", severity: "warning", message: "Duplicate declaration", hint: "" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  expect diagnostics[0].severity to be 1
  expect diagnostics[1].severity to be 2
  expect text.contains(diagnostics[0].message, "Declare the name") to be yes
  expect text.contains(diagnostics[1].message, "Rename or remove") to be yes
  expect diagnostics[1].remedy to be "Rename or remove the duplicate declaration."
end

test "explicit hint overrides catalogue remedy"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "x"
  set errors to [
    { line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "Syntax", hint: "Insert 'end' here." }
  ]
  set d to rb_lsp_diag.map_compiler_errors(errors, src)[0]
  expect d.remedy to be "Insert 'end' here."
  expect text.contains(d.message, "Insert 'end' here.") to be yes
end

test "raw rb diagnostics records infer code, severity, and token underline length"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "set total to missing_name\n"
  set raw to "[{\"line\":1,\"column\":14,\"severity\":\"warning\",\"message\":\"Unknown variable missing_name\"}]"
  set diagnostics to rb_lsp_diag.diagnostics_from_json(raw, src)
  expect length(diagnostics) to be 1
  set d to diagnostics[0]
  expect d.code to be "RB002"
  expect d.severity to be 2
  expect d.range.start.line to be 0
  expect d.range.start.character to be 13
  expect d.range.finish.character to be 25
  expect text.contains(d.message, "Declare the name") to be yes
end

test "publish notification has LSP method, uri, and exact end key JSON"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "bad"
  set errors to [
    { line: 1, column: 1, length: 3, code: "RB001", severity: "error", message: "Unexpected token", hint: "" }
  ]
  set notification to rb_lsp_diag.publish_notification("file:///tmp/bad.rbl", errors, src, nothing)
  expect notification.jsonrpc to be "2.0"
  expect notification.method to be "textDocument/publishDiagnostics"
  expect notification.params.uri to be "file:///tmp/bad.rbl"
  expect length(notification.params.diagnostics) to be 1
  set encoded to rb_lsp_diag.publish_notification_json("file:///tmp/bad.rbl", errors, src, nothing)
  expect text.contains(encoded, "\"method\":\"textDocument/publishDiagnostics\"") to be yes
  expect text.contains(encoded, "\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":0,\"character\":3}}") to be yes
  expect text.contains(encoded, "\"code\":\"RB001\"") to be yes
  expect text.contains(encoded, "remedy:") to be yes
  set parsed to json_parse(encoded)
  expect parsed.jsonrpc to be "2.0"
  expect parsed.method to be "textDocument/publishDiagnostics"
  expect parsed.params.uri to be "file:///tmp/bad.rbl"
  expect length(parsed.params.diagnostics) to be 1
  expect parsed.params.diagnostics[0].range.start.character to be 0
  expect text.contains(encoded, "\"end\":{\"line\":0,\"character\":3}") to be yes
end

test "empty error list clears diagnostics"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set notification to rb_lsp_diag.publish_notification("file:///ok.rbl", [], "ok", nothing)
  expect length(notification.params.diagnostics) to be 0
  set encoded to rb_lsp_diag.publish_notification_json("file:///ok.rbl", [], "ok", nothing)
  expect text.contains(encoded, "\"diagnostics\":[]") to be yes
end

test "raw compiler diagnostic JSON end-to-end publish payload"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "to bad(x)\n  give x +\nend"
  set raw to "[{\"line\":2,\"column\":11,\"severity\":\"error\",\"message\":\"Unexpected token Newline\"}]"
  set encoded to rb_lsp_diag.publish_raw_json("file:///tmp/bad.rbl", raw, src, nothing)
  set parsed to json_parse(encoded)
  expect parsed.method to be "textDocument/publishDiagnostics"
  expect length(parsed.params.diagnostics) to be 1
  expect parsed.params.diagnostics[0].code to be "RB001"
  expect parsed.params.diagnostics[0].source to be "redblue"
  expect text.contains(parsed.params.diagnostics[0].message, "remedy:") to be yes
end

test "overbroad substrings do not misclassify codes or remedies"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  expect rb_lsp_diag.infer_code("append failed") to be "RB000"
  expect rb_lsp_diag.infer_code("prototype mismatch") to be "RB000"
  expect rb_lsp_diag.infer_code("stringify error") to be "RB000"
  expect rb_lsp_diag.infer_code("sender unknown") to be "RB002"
  expect rb_lsp_diag.infer_code("UNKNOWN variable") to be "RB002"
  expect rb_lsp_diag.infer_code("Mismatched TYPE") to be "RB003"
  expect rb_lsp_diag.infer_code("Unterminated STRING literal") to be "RB004"
  expect rb_lsp_diag.infer_code("DUPLICATE declaration") to be "RB005"
  expect rb_lsp_diag.infer_code("Missing END statement") to be "RB001"
  expect rb_lsp_diag.remedy_for("CUSTOM", "append failed") to be "Review the highlighted range and apply the compiler's suggested fix."
  expect rb_lsp_diag.remedy_for("CUSTOM", "UNKNOWN name") to be "Declare the name or correct its spelling."
  expect rb_lsp_diag.remedy_for("custom", "prototype mismatch") to be "Review the highlighted range and apply the compiler's suggested fix."
  expect rb_lsp_diag.remedy_for("rb002", "unrelated") to be "Declare the name or correct its spelling."
  expect rb_lsp_diag.severity_number("Warning") to be 2
  expect rb_lsp_diag.severity_number("WARNING") to be 2
  expect rb_lsp_diag.severity_number("Info") to be 3
  expect rb_lsp_diag.severity_number("INFORMATION") to be 3
  expect rb_lsp_diag.severity_number("Hint") to be 4
  expect rb_lsp_diag.severity_number("ERROR") to be 1
  expect rb_lsp_diag.severity_number("nonsense") to be 1
  expect rb_lsp_diag.severity_number(nothing) to be 1
end


test "theorem: every mapped diagnostic is well-formed and has a remedy"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "😀x
next"
  set errors to [
    { line: 1, column: 2, length: 1, code: "RB002", severity: "error", message: "Unknown variable x", hint: "" },
    { line: 2, column: 1, length: 4, code: "RB003", severity: "warning", message: "Type mismatch", hint: "" },
    { line: 99, column: 99, length: 0, code: "RB000", severity: "info", message: "Weird position", hint: "" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  for each d in diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  expect rb_lsp_diag_theorems.remedy_tip_nonempty("RB001", "missing end") to be yes
  expect rb_lsp_diag_theorems.remedy_tip_nonempty("CUSTOM", "append failed") to be yes
  expect rb_lsp_diag_theorems.underline_range_well_formed(errors[0], src) to be yes
  expect rb_lsp_diag_theorems.underline_range_well_formed(errors[1], src) to be yes
  expect rb_lsp_diag_theorems.underline_range_well_formed(errors[2], src) to be yes
  expect rb_lsp_diag_theorems.diagnostic_well_formed(errors[0], src) to be yes
  expect rb_lsp_diag_theorems.diagnostic_well_formed(errors[2], src) to be yes
  // Connect the runtime-mapped records back to the same raw model inputs.
  for each e in errors
    set normalized to rb_lsp_diag.to_diagnostic(e, src)
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(normalized, src) to be yes
    expect rb_lsp_diag_theorems.normalized_diagnostic_well_formed(e, src) to be yes
  end
end
test "inferred token underlines stop at punctuation and are bounded"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  expect rb_lsp_diag.infer_length("set x to \"hello\"", 1, 10) to be 1
  expect rb_lsp_diag.infer_length("set x to 'hello'", 1, 10) to be 1
  expect rb_lsp_diag.infer_length("x # comment", 1, 3) to be 1
  expect rb_lsp_diag.infer_length("key: value", 1, 4) to be 1
  expect rb_lsp_diag.infer_length("a=b", 1, 1) to be 1
  expect rb_lsp_diag.infer_length("set max_value to 1", 1, 5) to be 9
  expect rb_lsp_diag.infer_length("set x to (a, b)", 1, 5) to be 1
  set big to "x"
  set count to 0
  while count < 1500
    set big to big + "a"
    set count to count + 1
  end
  expect rb_lsp_diag.infer_length(big, 1, 1) to be rb_lsp_diag.max_token_scan()
end

test "UTF-16 positions account for astral characters"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "😀x"
  set errors to [
    { line: 1, column: 2, length: 1, code: "RB002", severity: "error", message: "Unknown variable x", hint: "" },
    { line: 1, column: 1, length: 1, code: "RB002", severity: "error", message: "Unknown variable emoji", hint: "" },
    { line: 1, column: 2, length: 0, code: "RB002", severity: "error", message: "Unknown variable x", hint: "" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  expect diagnostics[0].range.start.character to be 2
  expect diagnostics[0].range.finish.character to be 3
  expect diagnostics[1].range.start.character to be 0
  expect diagnostics[1].range.finish.character to be 2
  expect diagnostics[2].range.start.character to be 2
  expect diagnostics[2].range.finish.character to be 3
  expect rb_lsp_diag.utf16_length("😀x") to be 3
  expect rb_lsp_diag.utf16_length("café") to be 4
  expect rb_lsp_diag.utf16_offset("😀x", 1) to be 2
  expect rb_lsp_diag.utf16_offset("éx", 1) to be 1
end

test "CRLF, lone CR, and mixed line endings normalize for ranges"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "😀x\r\nnext\rlast\n"
  set cases to [
    { line: 1, column: 2, length: 1, message: "Unknown x" },
    { line: 2, column: 2, length: 2, message: "Type mismatch" },
    { line: 3, column: 1, length: 1, message: "Duplicate declaration" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(cases, src)
  expect diagnostics[0].range.start.line to be 0
  expect diagnostics[0].range.start.character to be 2
  expect diagnostics[0].range.finish.character to be 3
  expect diagnostics[1].range.start.line to be 1
  expect diagnostics[1].range.start.character to be 1
  expect diagnostics[1].range.finish.character to be 3
  expect diagnostics[2].range.start.line to be 2
  expect diagnostics[2].range.start.character to be 0
  expect diagnostics[2].range.finish.character to be 1
  set lines to rb_lsp_diag.split_lines(src)
  expect length(lines) to be 4
  expect lines[1] to be "next"
  expect lines[2] to be "last"
  set raw to "[{\"line\":2,\"column\":1,\"message\":\"Unknown variable next\"}]"
  set from_json to rb_lsp_diag.diagnostics_from_json(raw, "one\r\ntwo\r\n")
  expect from_json[0].range.start.line to be 1
  expect from_json[0].range.start.character to be 0
  expect from_json[0].range.finish.character to be 3
end

test "empty source and hostile positions stay well formed"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to ""
  set errors to [
    { line: 1, column: 1, length: 0, code: "RB000", severity: "error", message: "Empty", hint: "" },
    { line: 1, column: 1, length: 1, code: "RB000", severity: "error", message: "Empty", hint: "" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  expect length(diagnostics) to be 2
  for each d in diagnostics
    expect d.range.start.line to be 0
    expect d.range.start.character to be 0
    expect d.range.finish.line to be 0
    expect d.range.finish.character to be 0
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  set hostile_src to "abc"
  set hostile to [
    { line: -5, column: -3, length: -2, code: "RB000", severity: "error", message: "Negative", hint: "" },
    { line: 999999999, column: 999999999, length: 999999999, code: "RB000", severity: "error", message: "Huge", hint: "" },
    { line: 1.9, column: 1.2, length: 1.8, code: "RB000", severity: "error", message: "Float", hint: "" }
  ]
  set hostile_diagnostics to rb_lsp_diag.map_compiler_errors(hostile, hostile_src)
  expect length(hostile_diagnostics) to be 3
  expect hostile_diagnostics[0].range.start.character to be 0
  expect hostile_diagnostics[0].range.finish.character to be 3
  expect hostile_diagnostics[1].range.start.line to be 0
  expect hostile_diagnostics[1].range.start.character to be 3
  expect hostile_diagnostics[1].range.finish.character to be 3
  expect hostile_diagnostics[2].range.start.line to be 0
  expect hostile_diagnostics[2].range.start.character to be 0
  expect hostile_diagnostics[2].range.finish.character to be 1
  for each d in hostile_diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, hostile_src) to be yes
  end
end

test "malformed, non-list, and schema-fuzzed JSON is handled safely"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  expect length(rb_lsp_diag.diagnostics_from_json("{not json", "x")) to be 0
  expect length(rb_lsp_diag.diagnostics_from_json("[", "x")) to be 0
  expect length(rb_lsp_diag.diagnostics_from_json("null", "x")) to be 0
  expect length(rb_lsp_diag.diagnostics_from_json("42", "x")) to be 0
  expect length(rb_lsp_diag.diagnostics_from_json("{\"line\":1}", "x")) to be 0
  expect length(rb_lsp_diag.diagnostics_from_json(nothing, "x")) to be 0
  expect length(rb_lsp_diag.map_raw_diagnostics("not a list", "x")) to be 0
  expect length(rb_lsp_diag.map_compiler_errors(nothing, "x")) to be 0
  set fuzz to "[null,42,\"text\",[],{},{\"line\":\"1\",\"column\":1,\"message\":\"Unknown\"},{\"line\":1,\"column\":1,\"message\":null},{\"line\":1,\"column\":1},{\"line\":1,\"column\":1,\"message\":\"Unknown name\",\"code\":99,\"length\":\"bad\",\"severity\":7,\"hint\":[]},{\"line\":2,\"column\":2,\"message\":\"Type mismatch\"}]"
  set src to "first line\nset y to 1"
  set diagnostics to rb_lsp_diag.diagnostics_from_json(fuzz, src)
  expect length(diagnostics) to be 2
  expect diagnostics[0].code to be "RB002"
  expect diagnostics[0].severity to be 1
  expect diagnostics[0].range.start.line to be 0
  expect diagnostics[0].range.finish.character to be 5
  expect diagnostics[1].code to be "RB003"
  expect diagnostics[1].range.start.line to be 1
  expect diagnostics[1].range.start.character to be 1
  expect diagnostics[1].range.finish.character to be 3
  for each d in diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  set raw_list to [
    nothing,
    42,
    { line: 1, column: 1, message: "Unknown x" },
    { line: 1, column: 1, message: "Unknown y", severity: "Warning" }
  ]
  set mapped to rb_lsp_diag.map_raw_diagnostics(raw_list, "abc")
  expect length(mapped) to be 2
  expect mapped[1].severity to be 2
end

test "wire JSON includes remedy and optional document version"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "set x to missing"
  set raw to "[{\"line\":1,\"column\":10,\"message\":\"Unknown variable missing\"}]"
  set encoded to rb_lsp_diag.publish_raw_json("file:///tmp/a.rbl", raw, src, 7)
  set parsed to json_parse(encoded)
  expect parsed.params.version to be 7
  expect length(parsed.params.diagnostics) to be 1
  set d to parsed.params.diagnostics[0]
  expect d.code to be "RB002"
  expect d.remedy to be "Declare the name or correct its spelling."
  expect d.data.remedy to be "Declare the name or correct its spelling."
  expect text.contains(d.message, "remedy:") to be yes
  set errors to [
    { line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "Syntax", hint: "Insert 'end' here." }
  ]
  set no_version to json_parse(rb_lsp_diag.publish_notification_json("file:///tmp/a.rbl", errors, src, nothing))
  expect contains(keys(no_version.params), "version") to be no
  expect no_version.params.diagnostics[0].remedy to be "Insert 'end' here."
  set with_version to rb_lsp_diag.publish_notification("file:///tmp/a.rbl", errors, src, 9)
  expect with_version.params.version to be 9
  set encoded_versioned to rb_lsp_diag.publish_notification_json("file:///tmp/a.rbl", errors, src, 9)
  set parsed_versioned to json_parse(encoded_versioned)
  expect parsed_versioned.params.version to be 9
  expect parsed_versioned.params.diagnostics[0].remedy to be "Insert 'end' here."
  set bad_version to json_parse(rb_lsp_diag.publish_notification_json("file:///tmp/a.rbl", errors, src, -1))
  expect contains(keys(bad_version.params), "version") to be no
  set overflow_version to json_parse(rb_lsp_diag.publish_notification_json("file:///tmp/a.rbl", errors, src, 999999999999999999999))
  expect contains(keys(overflow_version.params), "version") to be no
  expect rb_lsp_diag.valid_version(3.9) to be 3
  expect rb_lsp_diag.valid_version(nothing) to be nothing
  expect rb_lsp_diag.valid_version("3") to be nothing
  expect rb_lsp_diag.valid_version(999999999999999999999) to be nothing
  expect rb_lsp_diag.valid_version(0) to be 0
end

test "remedy catalogue matches the canonical Lean model tips"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set expected_codes to ["RB001", "RB002", "RB003", "RB004", "RB005", "RB000"]
  // Treat lean/rb-lsp-diag.lean as the single source of truth for remedy text.
  set lean_path to "lean/rb-lsp-diag.lean"
  if files_exists(lean_path) == no then
    set lean_path to "../lean/rb-lsp-diag.lean"
  end
  expect files_exists(lean_path) to be yes
  set lean_text to files_read(lean_path)
  set lean_tips to []
  for each line in text.split(lean_text, "\n")
    if text.contains(line, "=> \"") == yes then
      set parts to text.split(line, "\"")
      if length(parts) >= 3 then
        append("lean_tips", parts[1])
      end
    end
  end
  set catalogue to rb_lsp_diag.remedy_catalogue()
  expect length(lean_tips) to be length(catalogue)
  expect length(catalogue) to be length(expected_codes)
  set i to 0
  while i < length(expected_codes)
    expect catalogue[i].code to be expected_codes[i]
    expect catalogue[i].tip to be lean_tips[i]
    expect rb_lsp_diag.remedy_for(expected_codes[i], "unrelated") to be lean_tips[i]
    expect rb_lsp_diag_theorems.remedy_tip_nonempty(expected_codes[i], "unrelated") to be yes
    set i to i + 1
  end
end

test "diagnostic count and underline scanning are bounded"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set many to []
  set limit to rb_lsp_diag.max_diagnostics()
  set i to 0
  while i < limit + 10
    append("many", { line: 1, column: 1, message: "Unknown x" })
    set i to i + 1
  end
  set diagnostics to rb_lsp_diag.map_compiler_errors(many, "x")
  expect length(diagnostics) to be limit
  set raw_many to []
  set i to 0
  while i < limit + 10
    append("raw_many", { line: 1, column: 1, message: "Unknown x" })
    set i to i + 1
  end
  expect length(rb_lsp_diag.map_raw_diagnostics(raw_many, "x")) to be limit
end

test "theorem module proves range, severity, and remedy invariants across dynamic paths"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set sources to ["alpha\nbeta", "bad", "", "😀x\r\nnext", "\"quoted\"\n# comment"]
  set errors to [
    { line: 1, column: 1, length: 0, code: "RB001", severity: "error", message: "Unexpected token", hint: "" },
    { line: 1, column: 2, length: 99, code: "RB003", severity: "warning", message: "Type mismatch", hint: "" },
    { line: 2, column: 1, length: 2, code: "RB002", severity: "error", message: "Unknown variable", hint: "" }
  ]
  expect rb_lsp_diag_theorems.remedy_tip_nonempty("RB001", "x") to be yes
  expect rb_lsp_diag_theorems.remedy_tip_nonempty("RB999", "unclassified") to be yes
  for each src in sources
    for each e in errors
      expect rb_lsp_diag_theorems.diagnostic_well_formed(e, src) to be yes
      expect rb_lsp_diag_theorems.normalized_diagnostic_well_formed(e, src) to be yes
    end
    set raw_records to [
      { line: 1, column: 1, message: "Unknown variable x" },
      { line: 2, column: 1, message: "Type mismatch", severity: "Warning", length: 0 }
    ]
    set mapped to rb_lsp_diag.map_raw_diagnostics(raw_records, src)
    for each d in mapped
      expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
    end
    set raw_json to "[{\"line\":1,\"column\":1,\"message\":\"Unknown variable x\"}]"
    expect rb_lsp_diag_theorems.json_diagnostic_well_formed(raw_json, src) to be yes
  end
end

test "map_raw_diagnostics and publish_raw_json handle direct adversarial inputs"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "set x to 1\nset y to x"
  set raw to [
    { line: 1, column: 5, message: "Unknown variable x", severity: "warning" },
    { line: 2, column: 1, message: "Duplicate declaration", severity: "HINT" },
    "not a record",
    { line: 0, column: 0, message: "Weird position" }
  ]
  set mapped to rb_lsp_diag.map_raw_diagnostics(raw, src)
  expect length(mapped) to be 3
  expect mapped[0].severity to be 2
  expect mapped[1].severity to be 4
  expect mapped[2].range.start.line to be 0
  for each d in mapped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  set bad_json to rb_lsp_diag.publish_raw_json("file:///tmp/x.rbl", "not-json", src, nothing)
  set bad_parsed to json_parse(bad_json)
  expect bad_parsed.method to be "textDocument/publishDiagnostics"
  expect length(bad_parsed.params.diagnostics) to be 0
  set non_list to rb_lsp_diag.publish_raw_json("file:///tmp/x.rbl", "{\"line\":1}", src, nothing)
  set non_list_parsed to json_parse(non_list)
  expect length(non_list_parsed.params.diagnostics) to be 0
end

test "NaN infinity and wrong-typed numeric fields are sanitized"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "hello world"
  set huge to 999999999999999999999
  set nhuge to 0 - 999999999999999999999
  set errors to [
    { line: huge, column: huge, length: huge, code: "RB001", severity: "error", message: "Huge pos", hint: "" },
    { line: nhuge, column: nhuge, length: nhuge, code: "RB001", severity: "error", message: "Neg huge pos", hint: "" },
    { line: 1.9, column: 2.8, length: 1.7, code: "RB001", severity: "error", message: "Float pos", hint: "" },
    { line: "1", column: "2", length: "3", code: "RB002", severity: "warning", message: "String nums", hint: "" },
    { line: nothing, column: nothing, length: nothing, code: "RB002", severity: "warning", message: "Null nums", hint: "" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  // Huge out-of-safe-integer values are rejected; finite float positions survive.
  expect length(diagnostics) to be 1
  expect rb_lsp_diag.is_valid_raw_record(errors[0]) to be no
  expect rb_lsp_diag.is_valid_raw_record(errors[1]) to be no
  expect rb_lsp_diag.is_valid_raw_record(errors[2]) to be yes
  expect rb_lsp_diag.is_valid_raw_record(errors[3]) to be no
  expect rb_lsp_diag.is_valid_raw_record(errors[4]) to be no
  expect diagnostics[0].range.start.line to be 0
  expect diagnostics[0].range.start.character to be 1
  expect diagnostics[0].range.finish.character to be 2
  for each d in diagnostics
    expect d.range.start.line >= 0 to be yes
    expect d.range.start.character >= 0 to be yes
    expect d.range.finish.character >= d.range.start.character to be yes
    expect d.range.finish.character <= rb_lsp_diag.utf16_length("hello world") to be yes
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  expect rb_lsp_diag.sanitize_position(huge, 1) to be 1
  expect rb_lsp_diag.sanitize_position(nhuge, 1) to be 1
  expect rb_lsp_diag.sanitize_position("x", 1) to be 1
  expect rb_lsp_diag.sanitize_position(nothing, 1) to be 1
  expect rb_lsp_diag.sanitize_position(5000000000, 1) to be 1000000000
  expect rb_lsp_diag.sanitize_position(-5000000000, 1) to be 1
  expect rb_lsp_diag.sanitize_length(huge, 0) to be 0
  expect rb_lsp_diag.sanitize_length(nhuge, 0) to be 0
  expect rb_lsp_diag.sanitize_length("x", 0) to be 0
  expect rb_lsp_diag.sanitize_length(nothing, 0) to be 0
  expect rb_lsp_diag.sanitize_length(5000000000, 0) to be 1000000000
  expect rb_lsp_diag.sanitize_length(-5000000000, 0) to be 0
  set from_json to rb_lsp_diag.diagnostics_from_json("[{\"line\":1e309,\"column\":-1e309,\"length\":1e309,\"message\":\"overflow\"}]", src)
  expect length(from_json) to be 0
end

test "JSON serialization round trip preserves remedy and range fields"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "set x to 😀\nset y to z"
  set errors to [
    { line: 1, column: 10, length: 1, code: "RB002", severity: "error", message: "Unknown variable 😀", hint: "" },
    { line: 2, column: 10, length: 1, code: "RB002", severity: "warning", message: "Unknown variable z", hint: "" }
  ]
  set encoded to rb_lsp_diag.publish_notification_json("file:///tmp/u.rbl", errors, src, 2)
  set parsed to json_parse(encoded)
  expect parsed.jsonrpc to be "2.0"
  expect parsed.method to be "textDocument/publishDiagnostics"
  expect parsed.params.uri to be "file:///tmp/u.rbl"
  expect parsed.params.version to be 2
  expect length(parsed.params.diagnostics) to be 2
  expect parsed.params.diagnostics[0].range.start.line to be 0
  expect parsed.params.diagnostics[0].range.start.character to be 9
  expect text.contains(encoded, "\"end\":{") to be yes
  expect text.contains(encoded, "\"finish\"") to be no
  expect text.contains(encoded, "\"end\":{\"line\":0,\"character\":11}") to be yes
  expect parsed.params.diagnostics[0].remedy to be "Declare the name or correct its spelling."
  expect parsed.params.diagnostics[0].data.remedy to be "Declare the name or correct its spelling."
  expect parsed.params.diagnostics[1].severity to be 2
  expect text.contains(encoded, "\"end\":") to be yes
  expect text.contains(encoded, "\"finish\"") to be no
end

test "long source scanning is bounded and does not hang on adversarial lines"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set big to "x"
  set count to 0
  while count < 2000
    set big to big + "a"
    set count to count + 1
  end
  set errors to [
    { line: 1, column: 1, length: 0, code: "RB002", severity: "error", message: "Unknown variable " + big, hint: "" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, big)
  expect length(diagnostics) to be 1
  expect diagnostics[0].range.finish.character <= rb_lsp_diag.max_token_scan() to be yes
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(diagnostics[0], big) to be yes
  set long_msg to "Unknown "
  set i to 0
  while i < 5000
    set long_msg to long_msg + "x"
    set i to i + 1
  end
  expect rb_lsp_diag.infer_code(long_msg) to be "RB002"
end


test "adversarial schema records are ignored or normalized safely"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "alpha\nbeta gamma"
  set bad to [
    "oops",
    42,
    nothing,
    yes,
    [],
    { line: 1, column: 1, message: "ok" },
    { line: "x", column: 2, message: "bad line type" },
    { line: 2, column: "y", message: "bad column type" },
    { line: 2, column: 1, message: nothing, code: "RB002", severity: "warning" },
    { line: 2, column: 1, message: "has bad length", length: "nope" },
    { line: 2, column: 1, message: "has bad severity", severity: 7 },
    { line: 2, column: 1, message: "missing remedy field", code: "RB001" },
    { line: 2, column: 1, message: "nan-like", length: 0 - 1, hint: 5 }
  ]
  set mapped to rb_lsp_diag.map_compiler_errors(bad, src)
  // only records with finite numeric line/column and text message survive validation
  expect length(mapped) to be 5
  for each d in mapped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
    expect type_of(d.remedy) to be "text"
    expect length(d.remedy) > 0 to be yes
  end
  set raw_mapped to rb_lsp_diag.map_raw_diagnostics(bad, src)
  expect length(raw_mapped) to be 5
  for each d in raw_mapped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  // malformed JSON containing mixed schema junk is also sanitized
  set fuzz_json to "[null,42,\"x\",{\"line\":1,\"column\":1,\"message\":\"ok\"},{\"line\":\"x\",\"column\":1,\"message\":\"bad\"},{\"line\":2,\"column\":1,\"message\":\"ok2\",\"severity\":\"warning\",\"hint\":{}}]"
  set fuzz_mapped to rb_lsp_diag.diagnostics_from_json(fuzz_json, src)
  expect length(fuzz_mapped) to be 2
  expect fuzz_mapped[0].range.start.line to be 0
  expect fuzz_mapped[1].severity to be 2
end

test "malformed and non-list JSON diagnostics return empty results"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "hello\nworld"
  set malformed to rb_lsp_diag.diagnostics_from_json("{not json", src)
  expect length(malformed) to be 0
  set truncated to rb_lsp_diag.diagnostics_from_json("[{\"line\":1,", src)
  expect length(truncated) to be 0
  set not_list_obj to rb_lsp_diag.diagnostics_from_json("{\"line\":1,\"column\":1,\"message\":\"x\"}", src)
  expect length(not_list_obj) to be 0
  set not_list_num to rb_lsp_diag.diagnostics_from_json("123", src)
  expect length(not_list_num) to be 0
  set not_list_str to rb_lsp_diag.diagnostics_from_json("\"oops\"", src)
  expect length(not_list_str) to be 0
  set null_json to rb_lsp_diag.diagnostics_from_json("null", src)
  expect length(null_json) to be 0
  set empty to rb_lsp_diag.diagnostics_from_json("", src)
  expect length(empty) to be 0
  set bool_json to rb_lsp_diag.diagnostics_from_json("true", src)
  expect length(bool_json) to be 0
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed("{bad", src) to be yes
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed("{\"line\":1}", src) to be yes
  set bad_publish to rb_lsp_diag.publish_raw_json("file:///tmp/bad.rbl", "{not json", src, 1)
  set bad_parsed to json_parse(bad_publish)
  expect bad_parsed.params.uri to be "file:///tmp/bad.rbl"
  expect bad_parsed.params.version to be 1
  expect length(bad_parsed.params.diagnostics) to be 0
end

test "publish_raw_json normalizes missing remedy and hostile payloads"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "set x to 1\nset y to 2"
  set raw to "[{\"line\":1,\"column\":5,\"message\":\"Unknown variable x\"},{\"line\":2,\"column\":1,\"message\":\"Duplicate declaration\",\"severity\":\"warning\",\"code\":\"RB005\"},\"junk\",{\"line\":-1,\"column\":-1,\"message\":\"bad pos\"}]"
  set encoded to rb_lsp_diag.publish_raw_json("file:///tmp/raw.rbl", raw, src, 3)
  set parsed to json_parse(encoded)
  expect parsed.method to be "textDocument/publishDiagnostics"
  expect parsed.params.version to be 3
  expect length(parsed.params.diagnostics) to be 3
  for each d in parsed.params.diagnostics
    expect type_of(d.remedy) to be "text"
    expect length(d.remedy) > 0 to be yes
    expect d.source to be "redblue"
    expect text.contains(encoded, "\"end\":") to be yes
    expect text.contains(encoded, "\"finish\"") to be no
  end
  set missing_remedy to parsed.params.diagnostics[0]
  expect missing_remedy.remedy to be "Declare the name or correct its spelling."
  expect text.contains(encoded, "\"remedy\":\"Declare the name or correct its spelling.\"") to be yes
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed(raw, src) to be yes

  // no-remedy raw record still emits explicit remedy in both message/data/field
  set raw2 to "[{\"line\":1,\"column\":1,\"message\":\"Syntax error\"}]"
  set encoded2 to rb_lsp_diag.publish_raw_json("file:///tmp/raw2.rbl", raw2, "oops", nothing)
  set parsed2 to json_parse(encoded2)
  expect parsed2.params.diagnostics[0].remedy to be "Check the highlighted syntax and add the missing delimiter or 'end'."
  expect parsed2.params.diagnostics[0].data.remedy to be "Check the highlighted syntax and add the missing delimiter or 'end'."
  expect text.contains(parsed2.params.diagnostics[0].message, "remedy:") to be yes
end

test "runtime theorem checks cover normalized and JSON wire paths"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "😀 café\nnext"
  set hostile to { line: 99.9, column: -2, length: 999999999, message: "Type mismatch", severity: "warning", code: "RB003" }
  expect rb_lsp_diag_theorems.normalized_diagnostic_well_formed(hostile, src) to be yes
  set normalized to rb_lsp_diag.to_diagnostic(hostile, src)
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(normalized, src) to be yes
  set raw_json to "[{\"line\":1,\"column\":2,\"message\":\"Unknown variable 😀\"},{\"line\":2,\"column\":1,\"message\":\"Missing end\"},\"bad\",{\"line\":0,\"column\":0,\"message\":\"weird\"}]"
  set mapped to rb_lsp_diag.diagnostics_from_json(raw_json, src)
  expect length(mapped) to be 3
  for each d in mapped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed(raw_json, src) to be yes
  set notification_json to rb_lsp_diag.publish_raw_json("file:///tmp/t.rbl", raw_json, src, nothing)
  set parsed to json_parse(notification_json)
  expect length(parsed.params.diagnostics) to be 3
  for each d in parsed.params.diagnostics
    // parsed JSON has end key; theorem record check expects internal range shape only when given runtime records.
    expect type_of(d.message) to be "text"
    expect length(d.remedy) > 0 to be yes
  end
end

test "unicode and CRLF boundaries are stable under hostile columns"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "A😀B\r\néx\rold"
  // columns are 1-based character indices in source line
  set errors to [
    { line: 1, column: 2, length: 1, message: "Unknown 😀", code: "RB002" },
    { line: 1, column: 3, length: 1, message: "Unknown B", code: "RB002" },
    { line: 2, column: 1, length: 1, message: "Unknown é", code: "RB002" },
    { line: 2, column: 2, length: 1, message: "Unknown x", code: "RB002" },
    { line: 3, column: 1, length: 3, message: "Unknown old", code: "RB002" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  expect diagnostics[0].range.start.character to be 1
  expect diagnostics[0].range.finish.character to be 3
  expect diagnostics[1].range.start.character to be 3
  expect diagnostics[1].range.finish.character to be 4
  expect diagnostics[2].range.start.line to be 1
  expect diagnostics[2].range.start.character to be 0
  expect diagnostics[2].range.finish.character to be 1
  expect diagnostics[3].range.start.character to be 1
  expect diagnostics[3].range.finish.character to be 2
  expect diagnostics[4].range.start.line to be 2
  expect diagnostics[4].range.finish.character to be 3
  for each d in diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
end

test "missing or empty message fields are rejected while huge finite positions sanitize"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "alpha\nbeta gamma"
  set records to [
    { line: 1, column: 1 },
    { line: 1, column: 1, message: "" },
    { line: 1, column: 1, message: nothing },
    { line: 1, column: 1, message: 42 },
    { line: 999999999999999999999, column: 999999999999999999999, message: "Unknown name" }
  ]
  expect rb_lsp_diag.is_valid_raw_record(records[0]) to be no
  expect rb_lsp_diag.is_valid_raw_record(records[1]) to be no
  expect rb_lsp_diag.is_valid_raw_record(records[2]) to be no
  expect rb_lsp_diag.is_valid_raw_record(records[3]) to be no
  expect rb_lsp_diag.is_valid_raw_record(records[4]) to be no
  set raw_mapped to rb_lsp_diag.map_raw_diagnostics(records, src)
  expect length(raw_mapped) to be 0
  set compiler_mapped to rb_lsp_diag.map_compiler_errors(records, src)
  expect length(compiler_mapped) to be 0
  set clamped_record to [
    { line: 5000000000, column: 5000000000, length: 5000000000, message: "Unknown name" }
  ]
  expect rb_lsp_diag.is_valid_raw_record(clamped_record[0]) to be yes
  set clamped to rb_lsp_diag.map_raw_diagnostics(clamped_record, src)
  expect length(clamped) to be 1
  expect clamped[0].range.start.line to be 1
  expect clamped[0].range.start.character to be 10
  expect clamped[0].range.finish.character to be 10
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(clamped[0], src) to be yes
  for each d in clamped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  set json_text to "[{\"line\":1,\"column\":1},{\"line\":1,\"column\":1,\"message\":\"\"},{\"line\":1,\"column\":1,\"message\":\"Unknown name\"}]"
  set from_json to rb_lsp_diag.diagnostics_from_json(json_text, src)
  expect length(from_json) to be 1
  expect from_json[0].code to be "RB002"
  set encoded to rb_lsp_diag.publish_raw_json("file:///tmp/edge.rbl", json_text, src, nothing)
  set parsed to json_parse(encoded)
  expect length(parsed.params.diagnostics) to be 1
  expect parsed.params.diagnostics[0].remedy to be "Declare the name or correct its spelling."
end

test "bounded diagnostic count prevents oversized payloads"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "x"
  set limit to rb_lsp_diag.max_diagnostics()
  set total to limit + 25
  set errors to []
  set i to 0
  while i < total
    append("errors", { line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "boom " + to_text(i), hint: "" })
    set i to i + 1
  end
  expect length(errors) to be total
  set mapped to rb_lsp_diag.map_compiler_errors(errors, src)
  expect length(mapped) to be limit
  expect mapped[0].message to be "boom 0 | remedy: Check the highlighted syntax and add the missing delimiter or 'end'."
  expect mapped[limit - 1].message to be "boom " + to_text(limit - 1) + " | remedy: Check the highlighted syntax and add the missing delimiter or 'end'."
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[0], src) to be yes
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[limit - 1], src) to be yes
  set raw_mapped to rb_lsp_diag.map_raw_diagnostics(errors, src)
  expect length(raw_mapped) to be limit
  expect raw_mapped[0].message to be "boom 0 | remedy: Check the highlighted syntax and add the missing delimiter or 'end'."
  // Total inspected records (including invalid entries) is bounded as well.
  set invalid_flood to []
  set j to 0
  while j < rb_lsp_diag.max_records_scanned() + 10
    append("invalid_flood", { line: "bad", column: 1, message: "Unknown x" })
    set j to j + 1
  end
  append("invalid_flood", { line: 1, column: 1, message: "after cap" })
  expect length(rb_lsp_diag.map_raw_diagnostics(invalid_flood, src)) to be 0
  expect length(rb_lsp_diag.map_compiler_errors(invalid_flood, src)) to be 0
end


test "adversarial raw records are rejected or normalized without crashing"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "hello\nworld"
  set bad to [
    1,
    "oops",
    nothing,
    [],
    {},
    { line: "x", column: 1, message: "bad line type" },
    { line: 1, column: "y", message: "bad col type" },
    { line: 1, column: 1, message: "" },
    { line: 1, column: 1, message: 42 },
    { line: 1, column: 1 },
    { column: 1, message: "missing line" },
    { line: 1, message: "missing column" },
    { line: -5, column: -9, length: -2, message: "negatives", code: "", severity: "nope", hint: 123 },
    { line: 0, column: 0, length: 0, message: "zero pos", severity: nothing },
    { line: 999999999999, column: 999999999999, length: 999999999999, message: "huge" },
    { line: 1.9, column: 2.8, length: 3.7, message: "floats" },
    { line: 1, column: 1, length: 1, message: "ok", code: "rb002", severity: "WARNING", hint: "  keep me  " }
  ]
  set diagnostics to rb_lsp_diag.map_raw_diagnostics(bad, src)
  // Only records with finite numeric line/column and non-empty text message should survive.
  expect length(diagnostics) to be 5
  for each d in diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  // negative positions clamp to line start
  set d0 to diagnostics[0]
  expect d0.range.start.line to be 0
  expect d0.range.start.character to be 0
  expect d0.severity to be 1
  // zero positions clamp to 1-based start
  set d1 to diagnostics[1]
  expect d1.range.start.line to be 0
  expect d1.range.start.character to be 0
  // huge positions clamp to last line/line end
  set d2 to diagnostics[2]
  expect d2.range.start.line to be 1
  expect d2.range.finish.line to be 1
  // float positions floor
  set d3 to diagnostics[3]
  expect d3.range.start.line to be 0
  expect d3.range.start.character to be 1
  expect d3.range.finish.character to be 4
  // valid record preserves trimmed code/hint/severity
  set d4 to diagnostics[4]
  expect d4.code to be "rb002"
  expect d4.severity to be 2
  expect d4.remedy to be "  keep me  "
end


test "URI is type-checked and bounded in JSON payloads"
  import rb_lsp_diag
  set src to "x"
  set err to [{ line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "boom", hint: "" }]
  set n1 to rb_lsp_diag.publish_notification_json(nothing, err, src, nothing)
  set p1 to json_parse(n1)
  expect p1.params.uri to be ""
  expect length(p1.params.diagnostics) to be 1

  set n2 to rb_lsp_diag.publish_notification_json(123, err, src, nothing)
  set p2 to json_parse(n2)
  expect p2.params.uri to be ""

  set long_uri to ""
  set i to 0
  while i < 9000
    set long_uri to long_uri + "a"
    set i to i + 1
  end
  set n3 to rb_lsp_diag.publish_notification_json(long_uri, err, src, nothing)
  set p3 to json_parse(n3)
  expect length(p3.params.uri) to be rb_lsp_diag.max_uri_length()

  set params to rb_lsp_diag.publish_params(nothing, err, src, nothing)
  expect params.uri to be ""
end

test "oversized and deeply nested JSON inputs are rejected safely"
  import rb_lsp_diag
  set src to "x"
  // deeply nested
  set nested to "0"
  set i to 0
  while i < 80
    set nested to "[" + nested + "]"
    set i to i + 1
  end
  set d to rb_lsp_diag.diagnostics_from_json(nested, src)
  expect length(d) to be 0
  // oversized input (build by doubling to avoid quadratic concatenation)
  set big to "[{\"line\":1,\"column\":1,\"message\":\"x\"}]xxxxxxxxxxxxxxxx"
  set j to 0
  while j < 16
    set big to big + big
    set j to j + 1
  end
  expect length(big) > rb_lsp_diag.max_json_input() to be yes
  set d2 to rb_lsp_diag.diagnostics_from_json(big, src)
  expect length(d2) to be 0
end

test "field bounds and numeric validation are enforced"
  import rb_lsp_diag
  set src to "hello world"
  set long_msg to ""
  set i to 0
  while i < 5000
    set long_msg to long_msg + "m"
    set i to i + 1
  end
  set long_hint to ""
  set j to 0
  while j < 2000
    set long_hint to long_hint + "h"
    set j to j + 1
  end
  set long_code to ""
  set k to 0
  while k < 300
    set long_code to long_code + "C"
    set k to k + 1
  end
  set errs to [{ line: 1, column: 1, length: 1, message: long_msg, hint: long_hint, code: long_code, severity: "warning" }]
  set mapped to rb_lsp_diag.map_compiler_errors(errs, src)
  expect length(mapped) to be 1
  expect length(mapped[0].message) <= rb_lsp_diag.max_message_length() + rb_lsp_diag.max_hint_length() + 20 to be yes
  expect length(mapped[0].remedy) <= rb_lsp_diag.max_hint_length() to be yes
  expect length(mapped[0].code) <= rb_lsp_diag.max_code_length() to be yes
  expect mapped[0].severity to be 2

  expect rb_lsp_diag.is_numeric_value(1) to be yes
  expect rb_lsp_diag.is_numeric_value(0) to be yes
  expect rb_lsp_diag.is_numeric_value(-1.5) to be yes
  expect rb_lsp_diag.is_numeric_value(nothing) to be no
  expect rb_lsp_diag.is_numeric_value("1") to be no
end

test "invalid flood does not prevent later valid records within scan bound"
  import rb_lsp_diag
  set src to "abc"
  set records to []
  set i to 0
  while i < 50
    append("records", { line: "bad", column: 1, message: "x" })
    set i to i + 1
  end
  append("records", { line: 1, column: 1, message: "Unknown z" })
  set mapped to rb_lsp_diag.map_raw_diagnostics(records, src)
  expect length(mapped) to be 1
  expect mapped[0].code to be "RB002"
end

test "publish_notification normalizes non-text uri"
  import rb_lsp_diag
  set src to "x"
  set err to [{ line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "boom", hint: "" }]
  set n to rb_lsp_diag.publish_notification(nothing, err, src, nothing)
  expect n.params.uri to be ""
  expect length(n.params.diagnostics) to be 1
  set n2 to rb_lsp_diag.publish_notification([], err, src, nothing)
  expect n2.params.uri to be ""
end

test "is_numeric_value rejects non-finite and non-number values"
  import rb_lsp_diag
  expect rb_lsp_diag.is_numeric_value(0) to be yes
  expect rb_lsp_diag.is_numeric_value(-3.5) to be yes
  expect rb_lsp_diag.is_numeric_value(999999999999999999999) to be no
  expect rb_lsp_diag.is_numeric_value(0 - 999999999999999999999) to be no
  expect rb_lsp_diag.is_numeric_value("0") to be no
  expect rb_lsp_diag.is_numeric_value(nothing) to be no
  expect rb_lsp_diag.is_numeric_value([]) to be no
end

test "is_word_character accepts ASCII letters digits underscore only"
  import rb_lsp_diag
  expect rb_lsp_diag.is_word_character("a") to be yes
  expect rb_lsp_diag.is_word_character("Z") to be yes
  expect rb_lsp_diag.is_word_character("_") to be yes
  expect rb_lsp_diag.is_word_character("7") to be yes
  expect rb_lsp_diag.is_word_character("-") to be no
  expect rb_lsp_diag.is_word_character(" ") to be no
  expect rb_lsp_diag.is_word_character("é") to be no
  expect rb_lsp_diag.is_word_character("") to be no
end

test "malformed and non-list JSON payloads return empty diagnostics"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "abc"
  set diagnostics_bad to rb_lsp_diag.diagnostics_from_json("{not json", src)
  expect length(diagnostics_bad) to be 0
  set diagnostics_obj to rb_lsp_diag.diagnostics_from_json("{\"line\":1}", src)
  expect length(diagnostics_obj) to be 0
  set diagnostics_null to rb_lsp_diag.diagnostics_from_json("null", src)
  expect length(diagnostics_null) to be 0
  set diagnostics_num to rb_lsp_diag.diagnostics_from_json("123", src)
  expect length(diagnostics_num) to be 0
  set diagnostics_str to rb_lsp_diag.diagnostics_from_json("\"hello\"", src)
  expect length(diagnostics_str) to be 0
  set diagnostics_empty to rb_lsp_diag.diagnostics_from_json("", src)
  expect length(diagnostics_empty) to be 0
  set diagnostics_ws to rb_lsp_diag.diagnostics_from_json("   ", src)
  expect length(diagnostics_ws) to be 0
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed("{not json", src) to be yes
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed("[]", src) to be yes
end

test "map_compiler_errors rejects invalid entries and caps flood"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "line1\nline2"
  set bad to [1, nothing, "x", { line: 1, message: "missing column" }]
  expect length(rb_lsp_diag.map_compiler_errors(bad, src)) to be 0
  expect length(rb_lsp_diag.map_compiler_errors(nothing, src)) to be 0
  expect length(rb_lsp_diag.map_compiler_errors("oops", src)) to be 0

  set many to []
  set i to 0
  while i < 10005
    append("many", { line: 1, column: 1, length: 1, code: "RB000", severity: "error", message: "flood", hint: "" })
    set i to i + 1
  end
  set mapped to rb_lsp_diag.map_compiler_errors(many, src)
  expect length(mapped) to be rb_lsp_diag.max_diagnostics()
  // Spot-check first and last mapped records are well formed.
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[0], src) to be yes
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[length(mapped) - 1], src) to be yes
end

test "publish_raw_json handles malformed payloads and preserves wire shape"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "abc"
  set encoded_bad to rb_lsp_diag.publish_raw_json("file:///bad.rbl", "{not json", src, 3)
  set parsed_bad to json_parse(encoded_bad)
  expect parsed_bad.method to be "textDocument/publishDiagnostics"
  expect parsed_bad.params.uri to be "file:///bad.rbl"
  expect parsed_bad.params.version to be 3
  expect length(parsed_bad.params.diagnostics) to be 0

  set encoded_nonlist to rb_lsp_diag.publish_raw_json("file:///bad.rbl", "{\"line\":1}", src, nothing)
  set parsed_nonlist to json_parse(encoded_nonlist)
  expect length(parsed_nonlist.params.diagnostics) to be 0
  // version omitted when not a valid finite non-negative number
  expect text.contains(encoded_nonlist, "\"version\"") to be no
end

test "publish_notification_json omits invalid version and keeps remedy in JSON"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "oops"
  set errors to [
    { line: 1, column: 1, length: 1, code: "RB002", severity: "error", message: "Unknown variable x", hint: "" }
  ]
  set encoded_neg to rb_lsp_diag.publish_notification_json("file:///v.rbl", errors, src, -1)
  expect text.contains(encoded_neg, "\"version\"") to be no
  set encoded_float to rb_lsp_diag.publish_notification_json("file:///v.rbl", errors, src, 2.9)
  set parsed_float to json_parse(encoded_float)
  expect parsed_float.params.version to be 2
  set encoded_big to rb_lsp_diag.publish_notification_json("file:///v.rbl", errors, src, 9999999999999)
  expect text.contains(encoded_big, "\"version\"") to be no
  set parsed_neg to json_parse(encoded_neg)
  expect parsed_neg.params.diagnostics[0].remedy to be "Declare the name or correct its spelling."
  expect parsed_neg.params.diagnostics[0].data.remedy to be "Declare the name or correct its spelling."
  expect text.contains(encoded_neg, "\"remedy\":\"Declare the name or correct its spelling.\"") to be yes
end

test "unicode and CRLF raw JSON mapping is well formed end-to-end"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "let 😀 = 1\r\nset café to 😀\r\n"
  set raw to "[{\"line\":1,\"column\":5,\"length\":1,\"message\":\"Unknown variable 😀\",\"severity\":\"warning\"},{\"line\":2,\"column\":5,\"length\":4,\"message\":\"Type mismatch\",\"code\":\"RB003\"}]"
  set diagnostics to rb_lsp_diag.diagnostics_from_json(raw, src)
  expect length(diagnostics) to be 2
  expect diagnostics[0].range.start.line to be 0
  expect diagnostics[0].range.start.character to be 4
  expect diagnostics[0].range.finish.character to be 6
  expect diagnostics[1].range.start.line to be 1
  expect diagnostics[1].range.start.character to be 4
  expect diagnostics[1].range.finish.character to be 8
  for each d in diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed(raw, src) to be yes
  set encoded to rb_lsp_diag.publish_raw_json("file:///u.rbl", raw, src, 1)
  set parsed to json_parse(encoded)
  expect parsed.params.diagnostics[0].range.start.character to be 4
  expect text.contains(encoded, "\"end\":{\"line\":0,\"character\":6}") to be yes
  expect text.contains(encoded, "\"finish\"") to be no
end

test "theorem: dynamic normalized and wire paths stay within Lean-modeled invariants"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "😀x\r\nnext"
  set raw_cases to [
    { line: 1, column: 2, length: 1, code: "RB002", severity: "error", message: "Unknown variable x", hint: "" },
    { line: 2, column: 1, length: 4, code: "RB003", severity: "warning", message: "Type mismatch", hint: "" },
    { line: 99, column: 99, length: 0, code: "RB000", severity: "info", message: "Weird position", hint: "" },
    { line: -1, column: -2, length: -3, code: "", severity: "bogus", message: "Bad but present" }
  ]
  for each raw in raw_cases
    expect rb_lsp_diag_theorems.normalized_diagnostic_well_formed(raw, src) to be yes
  end
  set mapped to rb_lsp_diag.map_raw_diagnostics(raw_cases, src)
  expect length(mapped) to be 4
  for each d in mapped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  set raw_json to "[{\"line\":1,\"column\":2,\"length\":1,\"message\":\"Unknown variable x\"},{\"line\":2,\"column\":1,\"length\":4,\"message\":\"Type mismatch\",\"code\":\"RB003\"}]"
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed(raw_json, src) to be yes
  set from_json to rb_lsp_diag.diagnostics_from_json(raw_json, src)
  for each d in from_json
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
end

test "performance/bounds: long token scan and diagnostic flood are bounded"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set big to "x"
  set i to 0
  while i < 5000
    set big to big + "a"
    set i to i + 1
  end
  set inferred to rb_lsp_diag.infer_length(big, 1, 1)
  expect inferred to be rb_lsp_diag.max_token_scan()

  set src to "alpha beta gamma\nsecond line\nthird line"
  set many to []
  set j to 0
  while j < 1200
    append("many", { line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "Unexpected token", hint: "" })
    set j to j + 1
  end
  set mapped to rb_lsp_diag.map_compiler_errors(many, src)
  expect length(mapped) to be 1200
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[0], src) to be yes
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[1199], src) to be yes
end

test "JSON serialization escapes special characters and defaults missing remedy"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set raw_diag to {
    range: { start: { line: 0, character: 0 }, finish: { line: 0, character: 2 } },
    severity: 1,
    code: "RB\"002",
    source: "redblue",
    message: "line1\n\"quoted\"\\"
  }
  set encoded to rb_lsp_diag.diagnostic_json(raw_diag)
  set parsed to json_parse(encoded)
  expect parsed.code to be "RB\"002"
  expect parsed.message to be "line1\n\"quoted\"\\"
  expect parsed.remedy to be ""
  expect parsed.data.remedy to be ""
  expect text.contains(encoded, "\"end\":") to be yes
  expect text.contains(encoded, "\"finish\"") to be no
end

test "non-list compiler errors still produce a well-formed empty notification"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set encoded to rb_lsp_diag.publish_notification_json("file:///tmp/x.rbl", "not a list", "abc", 0)
  set parsed to json_parse(encoded)
  expect parsed.jsonrpc to be "2.0"
  expect parsed.method to be "textDocument/publishDiagnostics"
  expect parsed.params.version to be 0
  expect length(parsed.params.diagnostics) to be 0
end

test "wire position serialization clamps negative, huge, and invalid coordinates"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set d to {
    range: { start: { line: -5, character: 5000000000 }, finish: { line: 999999999999999999999, character: 2.9 } },
    severity: 99,
    code: "RB001",
    source: "redblue",
    message: "weird",
    remedy: "tip"
  }
  set encoded to rb_lsp_diag.diagnostic_json(d)
  set parsed to json_parse(encoded)
  expect parsed.range.start.line to be 0
  expect parsed.range.start.character to be rb_lsp_diag.max_lsp_coordinate()
  expect text.contains(encoded, "\"end\":{\"line\":0,\"character\":2}") to be yes
  expect parsed.severity to be 4
  expect rb_lsp_diag.position_json(nothing) to be "{\"line\":0,\"character\":0}"
  expect rb_lsp_diag.position_json({ line: "x", character: "y" }) to be "{\"line\":0,\"character\":0}"
  expect rb_lsp_diag.diagnostics_array_json(nothing) to be "[]"
  set empty_diag to json_parse(rb_lsp_diag.diagnostic_json(nothing))
  expect empty_diag.remedy to be ""
  expect text.contains(rb_lsp_diag.diagnostic_json(nothing), "\"end\":{\"line\":0,\"character\":0}") to be yes
end

test "whitespace-only messages and out-of-safe-range schema values are rejected"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "abc"
  set records to [
    { line: 1, column: 1, message: "   \t\n" },
    { line: 1, column: 1, message: "ok", code: " ", severity: "   ", hint: 5, length: -5 },
    { line: 1, column: 1, message: "ok", code: 42, length: "1", severity: 3, hint: [] },
    { line: 9007199254740992, column: 1, message: "too huge" },
    { line: 1, column: 9007199254740992, message: "too huge column" }
  ]
  expect rb_lsp_diag.is_valid_raw_record(records[0]) to be no
  expect rb_lsp_diag.is_valid_raw_record(records[3]) to be no
  expect rb_lsp_diag.is_valid_raw_record(records[4]) to be no
  set mapped to rb_lsp_diag.map_raw_diagnostics(records, src)
  expect length(mapped) to be 2
  expect mapped[0].code to be "RB000"
  expect mapped[0].severity to be 1
  expect mapped[0].remedy to be "Review the highlighted range and apply the compiler's suggested fix."
  expect mapped[0].range.start.line to be 0
  expect mapped[0].range.start.character to be 0
  expect mapped[0].range.finish.character to be 3
  expect mapped[1].code to be "RB000"
  expect mapped[1].severity to be 1
  expect mapped[1].remedy to be "Review the highlighted range and apply the compiler's suggested fix."
  for each d in mapped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
end

test "message classification scan bound and punctuation underlines are strict"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set prefix to ""
  set i to 0
  while i < rb_lsp_diag.max_message_scan() + 10
    set prefix to prefix + "a"
    set i to i + 1
  end
  expect rb_lsp_diag.infer_code(prefix + " unknown") to be "RB000"
  expect rb_lsp_diag.infer_code("unknown " + prefix) to be "RB002"
  expect rb_lsp_diag.infer_length("x; y", 1, 1) to be 1
  expect rb_lsp_diag.infer_length("x=y", 1, 1) to be 1
  expect rb_lsp_diag.infer_length("x#comment", 1, 1) to be 1
  expect rb_lsp_diag.infer_length("x\"y\"", 1, 1) to be 1
  expect rb_lsp_diag.infer_length("a\r\nb", 2, 1) to be 1
end

test "wire publication theorem connects parsed JSON to Lean-modeled invariants"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set sources to ["", "😀 café\r\nx", "plain\nline"]
  for each src in sources
    set errors to [
      { line: 1, column: 1, length: 0, code: "RB001", severity: "error", message: "Unexpected token", hint: "" },
      { line: 2, column: 3, length: 99, code: "RB002", severity: "warning", message: "Unknown variable x", hint: "" },
      { line: -4, column: 0, length: -1, code: "", severity: "hint", message: "Bad but present" }
    ]
    set encoded to rb_lsp_diag.publish_notification_json("file:///tmp/w.rbl", errors, src, 5)
    expect text.contains(encoded, "\"end\":") to be yes
    expect text.contains(encoded, "\"finish\"") to be no
    set parsed to json_parse(encoded)
    expect rb_lsp_diag_theorems.publish_notification_well_formed(parsed, src) to be yes
    expect parsed.params.version to be 5
    set raw to "[{\"line\":1,\"column\":1,\"message\":\"Unknown 😀\"},{\"line\":99,\"column\":99,\"message\":\"Type mismatch\",\"severity\":\"info\"},\"junk\"]"
    set raw_encoded to rb_lsp_diag.publish_raw_json("file:///tmp/w.rbl", raw, src, nothing)
    set raw_parsed to json_parse(raw_encoded)
    expect rb_lsp_diag_theorems.publish_notification_well_formed(raw_parsed, src) to be yes
    expect contains(keys(raw_parsed.params), "version") to be no
  end
end

test "every punctuation delimiter stops inferred token underlines"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set puncts to ["\"", "'", "`", "#", ";", ":", "=", "(", ")", "[", "]", "{", "}", ",", ".", "+", "-", "*", "/", "%", "<", ">", "!", "?", "&", "|", "^", "~", "@", "$", "\\"]
  for each p in puncts
    expect rb_lsp_diag.is_token_character(p) to be no
    expect rb_lsp_diag.infer_length("x" + p + "rest", 1, 1) to be 1
  end
  expect rb_lsp_diag.infer_length("café=1", 1, 1) to be 4
  expect rb_lsp_diag.infer_length("  \t x", 1, 4) to be 1
  expect rb_lsp_diag.infer_length("x\r\ny", 2, 1) to be 1
end

test "escaped surrogate duplicate-key and malformed JSON payloads stay well formed"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "😀x\r\ncafé"
  set mixed to "[{\"line\":1,\"column\":2,\"message\":\"Unknown \\\"😀\\\"\"},{\"line\":2,\"column\":1,\"message\":\"Unknown café\",\"line\":2},{\"line\":1,\"column\":1,\"message\":\"Syntax\"},null,{\"line\":1,\"column\":1,\"message\":\"\"},{\"line\":1,\"column\":1,\"message\":\"Unknown\",\"length\":999999999,\"code\":null,\"severity\":[]}]"
  set diagnostics to rb_lsp_diag.diagnostics_from_json(mixed, src)
  expect length(diagnostics) to be 4
  for each d in diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
  expect diagnostics[0].code to be "RB002"
  expect diagnostics[2].code to be "RB001"
  expect rb_lsp_diag_theorems.json_diagnostic_well_formed(mixed, src) to be yes
  set encoded to rb_lsp_diag.publish_raw_json("file:///tmp/esc.rbl", mixed, src, 0)
  expect rb_lsp_diag_theorems.publish_notification_well_formed(json_parse(encoded), src) to be yes
  set surrogate to "[{\"line\":1,\"column\":2,\"message\":\"Unknown \\ud83d\\ude00\"}]"
  set surrogate_diagnostics to rb_lsp_diag.diagnostics_from_json(surrogate, src)
  expect length(surrogate_diagnostics) to be 1
  expect surrogate_diagnostics[0].code to be "RB002"
  expect surrogate_diagnostics[0].range.start.character to be 2
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(surrogate_diagnostics[0], src) to be yes
  expect rb_lsp_diag.diagnostics_from_json("[NaN]", src) to be []
  expect rb_lsp_diag.diagnostics_from_json("[1e309]", src) to be []
  expect length(rb_lsp_diag.diagnostics_from_json("[{\"line\":1,\"column\":1,\"message\":\"x\",}]", src)) to be 1
end

test "document version handling is consistent across both publish paths"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "oops"
  set errors to [
    { line: 1, column: 1, length: 1, code: "RB002", severity: "error", message: "Unknown variable x", hint: "" }
  ]
  set raw to "[{\"line\":1,\"column\":1,\"message\":\"Unknown variable x\"}]"
  set versions to [-1, 0, 2.9, 1000000000, 1000000001, 999999999999999999999, "4", nothing]
  set expected to [nothing, 0, 2, 1000000000, nothing, nothing, nothing, nothing]
  set i to 0
  while i < length(versions)
    set encoded to rb_lsp_diag.publish_notification_json("file:///tmp/v.rbl", errors, src, versions[i])
    set parsed to json_parse(encoded)
    if expected[i] == nothing then
      expect contains(keys(parsed.params), "version") to be no
    else
      expect parsed.params.version to be expected[i]
    end
    expect rb_lsp_diag_theorems.publish_notification_well_formed(parsed, src) to be yes
    set raw_encoded to rb_lsp_diag.publish_raw_json("file:///tmp/v.rbl", raw, src, versions[i])
    set raw_parsed to json_parse(raw_encoded)
    if expected[i] == nothing then
      expect contains(keys(raw_parsed.params), "version") to be no
    else
      expect raw_parsed.params.version to be expected[i]
    end
    expect rb_lsp_diag_theorems.publish_notification_well_formed(raw_parsed, src) to be yes
    set i to i + 1
  end
end

test "oversized JSON input and diagnostic flood are bounded"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  expect rb_lsp_diag.max_json_input() >= 100000 to be yes
  set chunk to "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  set huge_text to ""
  set i to 0
  while i < rb_lsp_diag.max_json_input() / 100 + 20
    set huge_text to huge_text + chunk
    set i to i + 1
  end
  expect length(huge_text) > rb_lsp_diag.max_json_input() to be yes
  expect rb_lsp_diag.diagnostics_from_json(huge_text, "abc") to be []
  set empty_parsed to json_parse(rb_lsp_diag.publish_raw_json("file:///tmp/huge.rbl", huge_text, "abc", 1))
  expect length(empty_parsed.params.diagnostics) to be 0
  set flood to []
  set j to 0
  while j < rb_lsp_diag.max_diagnostics() + 25
    append("flood", { line: 1, column: 1, message: "Unknown x" })
    set j to j + 1
  end
  set mapped to rb_lsp_diag.map_compiler_errors(flood, "😀x")
  expect length(mapped) to be rb_lsp_diag.max_diagnostics()
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[0], "😀x") to be yes
  expect rb_lsp_diag_theorems.diagnostic_record_well_formed(mapped[length(mapped) - 1], "😀x") to be yes
  set mixed_flood to ["invalid", { line: 1, column: 1 }, { line: 1, column: 1, message: "Unknown x" }]
  expect length(rb_lsp_diag.map_compiler_errors(mixed_flood, "😀x")) to be 1
end

test "long UTF-16 lines stay bounded near astral characters and line ends"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set prefix to ""
  set i to 0
  while i < 2000
    set prefix to prefix + "😀"
    set i to i + 1
  end
  set src to prefix + "x\r\nlast"
  set errors to [
    { line: 1, column: 2001, length: 1, message: "Unknown x", code: "RB002" },
    { line: 1, column: 2000, length: 3, message: "Unknown 😀", code: "RB002" },
    { line: 2, column: 99, length: 0, message: "Type mismatch", code: "RB003" }
  ]
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  expect length(diagnostics) to be 3
  expect diagnostics[0].range.start.character to be 4000
  expect diagnostics[0].range.finish.character to be 4001
  expect diagnostics[1].range.start.character to be 3998
  expect diagnostics[1].range.finish.character to be 4001
  expect diagnostics[2].range.start.line to be 1
  for each d in diagnostics
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, src) to be yes
  end
end

test "uri values are validated and bounded on every publish path"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "x"
  set errors to [
    { line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "Syntax", hint: "" }
  ]
  set params_nil to rb_lsp_diag.publish_params(nothing, errors, src, 1)
  expect type_of(params_nil.uri) to be "text"
  expect params_nil.uri to be ""
  set params_obj to rb_lsp_diag.publish_params({ bad: "uri" }, errors, src, 1)
  expect type_of(params_obj.uri) to be "text"
  expect params_obj.uri to be ""
  set notification to rb_lsp_diag.publish_notification(42, errors, src, nothing)
  expect type_of(notification.params.uri) to be "text"
  expect notification.params.uri to be ""
  set parsed_bad to json_parse(rb_lsp_diag.publish_notification_json(nothing, errors, src, 1))
  expect parsed_bad.params.uri to be ""
  expect rb_lsp_diag.sanitize_uri(99) to be ""
  expect rb_lsp_diag.sanitize_uri("file:///ok.rbl") to be "file:///ok.rbl"
  set long_uri to "file:///tmp/"
  set i to 0
  while i < rb_lsp_diag.max_uri_length()
    set long_uri to long_uri + "a"
    set i to i + 1
  end
  expect length(rb_lsp_diag.sanitize_uri(long_uri)) to be rb_lsp_diag.max_uri_length()
  set parsed_long to json_parse(rb_lsp_diag.publish_raw_json(long_uri, "[]", src, nothing))
  expect length(parsed_long.params.uri) to be rb_lsp_diag.max_uri_length()
  expect parsed_long.method to be "textDocument/publishDiagnostics"
end

test "raw field lengths are bounded before validation and wire serialization"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "x"
  set huge_message to "Unknown "
  set i to 0
  while i < rb_lsp_diag.max_message_length() + 500
    set huge_message to huge_message + "a"
    set i to i + 1
  end
  set huge_code to ""
  set i to 0
  while i < rb_lsp_diag.max_code_length() + 50
    set huge_code to huge_code + "C"
    set i to i + 1
  end
  set huge_hint to ""
  set i to 0
  while i < rb_lsp_diag.max_hint_length() + 100
    set huge_hint to huge_hint + "H"
    set i to i + 1
  end
  set records to [
    { line: 1, column: 1, message: huge_message, code: huge_code, hint: huge_hint, severity: "warning" }
  ]
  expect rb_lsp_diag.is_valid_raw_record(records[0]) to be yes
  set mapped to rb_lsp_diag.map_raw_diagnostics(records, src)
  expect length(mapped) to be 1
  set d to mapped[0]
  expect length(d.code) to be rb_lsp_diag.max_code_length()
  expect length(d.remedy) to be rb_lsp_diag.max_hint_length()
  expect length(text.trim(d.message)) > 0 to be yes
  expect length(d.message) <= rb_lsp_diag.max_message_length() + rb_lsp_diag.max_hint_length() + 64 to be yes
  set encoded to rb_lsp_diag.diagnostic_json({
    range: { start: { line: 0, character: 0 }, finish: { line: 0, character: 1 } },
    severity: 2,
    code: huge_code,
    source: huge_code,
    message: huge_message,
    remedy: huge_hint
  })
  set parsed to json_parse(encoded)
  expect length(parsed.code) to be rb_lsp_diag.max_code_length()
  expect length(parsed.source) to be rb_lsp_diag.max_code_length()
  expect length(parsed.message) to be rb_lsp_diag.max_message_length()
  expect length(parsed.remedy) to be rb_lsp_diag.max_hint_length()
end

test "deeply nested JSON is bounded and quoted brackets do not consume depth"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set depth to rb_lsp_diag.max_json_depth() + 10
  set deep to ""
  set i to 0
  while i < depth
    set deep to deep + "["
    set i to i + 1
  end
  set i to 0
  while i < depth
    set deep to deep + "]"
    set i to i + 1
  end
  expect rb_lsp_diag.json_structure_within_depth(deep) to be no
  expect rb_lsp_diag.diagnostics_from_json(deep, "x") to be []
  set bracket_run to ""
  set i to 0
  while i < rb_lsp_diag.max_json_depth() + 10
    set bracket_run to bracket_run + "["
    set i to i + 1
  end
  set escaped to "[{\"line\":1,\"column\":1,\"message\":\"Unknown variable brackets " + bracket_run + " escaped \\\" still\"}]"
  expect rb_lsp_diag.json_structure_within_depth(escaped) to be yes
  set parsed_diagnostics to rb_lsp_diag.diagnostics_from_json(escaped, "x")
  expect length(parsed_diagnostics) to be 1
  expect parsed_diagnostics[0].code to be "RB002"
  expect rb_lsp_diag.json_structure_within_depth("[{\"line\":1,\"message\":\"unterminated") to be yes
end

test "word-character case insensitivity and finite numeric predicate"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  expect rb_lsp_diag.is_word_character("a") to be yes
  expect rb_lsp_diag.is_word_character("Z") to be yes
  expect rb_lsp_diag.is_word_character("_") to be yes
  expect rb_lsp_diag.is_word_character("7") to be yes
  expect rb_lsp_diag.is_word_character("-") to be no
  expect rb_lsp_diag.is_word_character("") to be no
  expect rb_lsp_diag.is_word_character(nothing) to be no
  expect rb_lsp_diag.is_numeric_value(3.5) to be yes
  expect rb_lsp_diag.is_numeric_value(0) to be yes
  expect rb_lsp_diag.is_numeric_value(nothing) to be no
  expect rb_lsp_diag.is_numeric_value("3") to be no
  expect rb_lsp_diag.is_numeric_value(999999999999999999999) to be no
  expect rb_lsp_diag.is_numeric_value(0 - 999999999999999999999) to be no
end

test "contract edge cases: URI types, capped whitespace validation, and lowercase word chars"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set src to "x"
  set bad_uri_params to rb_lsp_diag.publish_params(nothing, [], src, 1)
  expect bad_uri_params.uri to be ""
  set obj_uri_params to rb_lsp_diag.publish_params({ path: "x" }, [], src, nothing)
  expect obj_uri_params.uri to be ""
  set bad_uri_json to json_parse(rb_lsp_diag.publish_params_json({ x: 1 }, [], 1))
  expect bad_uri_json.uri to be ""
  expect bad_uri_json.version to be 1
  expect length(bad_uri_json.diagnostics) to be 0
  set long_uri to "file:///"
  set i to 0
  while i < rb_lsp_diag.max_uri_length() + 5
    set long_uri to long_uri + "u"
    set i to i + 1
  end
  expect length(rb_lsp_diag.publish_params(long_uri, [], src, nothing).uri) to be rb_lsp_diag.max_uri_length()
  expect json_parse(rb_lsp_diag.publish_params_json(long_uri, [], nothing)).uri to be rb_lsp_diag.sanitize_uri(long_uri)
  set spaced_message to ""
  set i to 0
  while i < rb_lsp_diag.max_message_length() + 16
    set spaced_message to spaced_message + " "
    set i to i + 1
  end
  set spaced_message to spaced_message + "late"
  expect rb_lsp_diag.is_valid_raw_record({ line: 1, column: 1, message: spaced_message }) to be no
  expect length(rb_lsp_diag.map_raw_diagnostics([{ line: 1, column: 1, message: spaced_message }], src)) to be 0
  expect rb_lsp_diag.is_word_character("m") to be yes
  expect rb_lsp_diag.is_word_character("Q") to be yes
  expect rb_lsp_diag.contains_word("append failed", "END") to be no
  expect rb_lsp_diag.contains_word("Unknown x", "UNKNOWN") to be yes
end

test "severity normalization and JSON depth boundary are bounded"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set huge_severity to ""
  set i to 0
  while i < rb_lsp_diag.max_code_length() + 64
    set huge_severity to huge_severity + "w"
    set i to i + 1
  end
  set huge_severity to huge_severity + "arning"
  expect rb_lsp_diag.severity_number(huge_severity) to be 1
  expect rb_lsp_diag.severity_number(nothing) to be 1
  expect rb_lsp_diag.severity_number("  warning  ") to be 2
  set raw_diag to rb_lsp_diag.to_diagnostic_in_lines({
    line: 1,
    column: 1,
    length: 1,
    message: "Unknown x",
    severity: huge_severity
  }, ["x"])
  expect raw_diag.severity to be 1
  expect length(raw_diag.message) <= rb_lsp_diag.max_message_length() + rb_lsp_diag.max_hint_length() + 64 to be yes
  set at_limit to ""
  set i to 0
  while i < rb_lsp_diag.max_json_depth()
    set at_limit to at_limit + "["
    set i to i + 1
  end
  set i to 0
  while i < rb_lsp_diag.max_json_depth()
    set at_limit to at_limit + "]"
    set i to i + 1
  end
  expect rb_lsp_diag.json_structure_within_depth(at_limit) to be yes
  expect rb_lsp_diag.json_structure_within_depth("[" + at_limit + "]") to be no
  expect rb_lsp_diag.json_structure_within_depth("{\"k\":" + at_limit + "}") to be no
end

test "adversarial classification boundaries and bounded token scan"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  expect rb_lsp_diag.is_word_character("a") to be yes
  expect rb_lsp_diag.is_word_character("Z") to be yes
  expect rb_lsp_diag.contains_word("ENDEND", "END") to be no
  expect rb_lsp_diag.contains_word("xEND", "END") to be no
  expect rb_lsp_diag.contains_word("ENDx", "END") to be no
  expect rb_lsp_diag.contains_word("END END", "END") to be yes
  expect rb_lsp_diag.contains_word("(END)", "END") to be yes
  expect rb_lsp_diag.contains_word("END_", "END") to be no
  expect rb_lsp_diag.contains_word("UNEXPECTED TOKEN", "UNEXPECTED TOKEN") to be yes
  expect rb_lsp_diag.contains_word("UNEXPECTED TOKENS", "UNEXPECTED TOKEN") to be no
  set blob to ""
  set tokens to ["newline", "delimiter", "end", "unexpected token", "syntax", "undefined", "unknown", "undeclared", "not defined", "type", "types", "string", "strings", "quote", "quotes", "duplicate", "duplicated", "already", "redeclaration"]
  set repeat_count to 0
  while repeat_count < 8
    for each token in tokens
      set blob to blob + token
    end
    set repeat_count to repeat_count + 1
  end
  expect length(blob) > 0 to be yes
  expect rb_lsp_diag.infer_code(blob) to be "RB000"
end

test "UTF-16 line index matches single-pass offsets across many diagnostics"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set line_one to ""
  set i to 0
  while i < 200
    set line_one to line_one + "😀"
    set i to i + 1
  end
  set line_one to line_one + "abc"
  set src to line_one + "\r\ncafé\nplain"
  set lines to rb_lsp_diag.split_lines(src)
  set expected_lines to [line_one, "café", "plain"]
  set errors to []
  set i to 0
  while i < 100
    set col to i * 2 + 1
    append("errors", { line: 1, column: col, length: 1, message: "Unknown x", code: "RB002" })
    set i to i + 1
  end
  append("errors", { line: 2, column: 2, length: 2, message: "Type mismatch" })
  append("errors", { line: 3, column: 3, length: 1, message: "Duplicate declaration" })
  set diagnostics to rb_lsp_diag.map_compiler_errors(errors, src)
  expect length(diagnostics) to be 102
  set idx to 0
  while idx < 100
    set col to idx * 2 + 1
    set start_index to col - 1
    set expected_start to rb_lsp_diag.utf16_offset(line_one, start_index)
    set expected_finish to rb_lsp_diag.utf16_offset(line_one, start_index + 1)
    expect diagnostics[idx].range.start.character to be expected_start
    expect diagnostics[idx].range.finish.character to be expected_finish
    set idx to idx + 1
  end
  expect diagnostics[100].range.start.line to be 1
  expect diagnostics[100].range.start.character to be 1
  expect diagnostics[100].range.finish.character to be 3
  expect diagnostics[101].range.start.line to be 2
  expect diagnostics[101].range.start.character to be 2
  expect diagnostics[101].range.finish.character to be 3
  expect rb_lsp_diag.utf16_span_offsets_indexed(line_one, rb_lsp_diag.utf16_line_index(line_one), 199, 201).start to be 398
  expect rb_lsp_diag.utf16_span_offsets_indexed(line_one, rb_lsp_diag.utf16_line_index(line_one), 199, 201).finish to be 401
end

test "record scan cap boundary and invalid-record short circuit"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set cap to rb_lsp_diag.max_records_scanned()
  set flood to []
  set i to 0
  while i < cap - 1
    append("flood", { line: "bad", column: 1, message: "x" })
    set i to i + 1
  end
  append("flood", { line: 1, column: 1, message: "Unknown x" })
  set mapped to rb_lsp_diag.map_raw_diagnostics(flood, "x")
  expect length(mapped) to be 1
  expect mapped[0].code to be "RB002"
  append("flood", { line: 1, column: 1, message: "Unknown y" })
  set mapped_again to rb_lsp_diag.map_raw_diagnostics(flood, "x")
  expect length(mapped_again) to be 1
  expect mapped_again[0].message to be mapped[0].message
  set huge_message to ""
  set i to 0
  while i < rb_lsp_diag.max_message_length() + 100
    set huge_message to huge_message + " "
    set i to i + 1
  end
  expect rb_lsp_diag.is_valid_raw_record({ line: "bad", column: 1, message: huge_message }) to be no
  expect rb_lsp_diag.is_valid_raw_record({ line: 1, column: "bad", message: huge_message }) to be no
  expect length(rb_lsp_diag.map_raw_diagnostics([{ line: "bad", column: 1, message: huge_message }], "x")) to be 0
end

test "uniform URI and structural payload hardening across all publish paths"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set errs to [{ line: 1, column: 1, length: 1, code: "RB001", severity: "error", message: "Syntax", hint: "" }]
  set bad_values to [nothing, yes, no, 42, 3.5, [], {}, ["file:///x"]]
  for each bad in bad_values
    set p to rb_lsp_diag.publish_params(bad, errs, "x", 1)
    expect p.uri to be ""
    expect type_of(p.uri) to be "text"
    set n to rb_lsp_diag.publish_notification(bad, errs, "x", 1)
    expect n.params.uri to be ""
    set parsed_json to json_parse(rb_lsp_diag.publish_notification_json(bad, errs, "x", 1))
    expect parsed_json.params.uri to be ""
    set parsed_raw_json to json_parse(rb_lsp_diag.publish_raw_json(bad, "[]", "x", 1))
    expect parsed_raw_json.params.uri to be ""
    expect parsed_raw_json.method to be "textDocument/publishDiagnostics"
  end
  set quoted_uri to "file:///tmp/a\"b\\c\n.rbl"
  set roundtrip to json_parse(rb_lsp_diag.publish_params_json(quoted_uri, errs, nothing))
  expect roundtrip.uri to be quoted_uri
  set max_uri to ""
  set i to 0
  while i < rb_lsp_diag.max_uri_length()
    set max_uri to max_uri + "u"
    set i to i + 1
  end
  expect length(rb_lsp_diag.sanitize_uri(max_uri)) to be rb_lsp_diag.max_uri_length()
  expect rb_lsp_diag.sanitize_uri(max_uri + "x") to be max_uri
  set weird_diags to [nothing, { range: "bad", severity: "bad", code: 42, message: {}, remedy: [] }]
  set parsed_weird to json_parse(rb_lsp_diag.publish_params_json("file:///x", weird_diags, nothing))
  expect length(parsed_weird.diagnostics) to be 2
  expect type_of(parsed_weird.diagnostics[0].remedy) to be "text"
  expect parsed_weird.diagnostics[1].range.start.character to be 0
end

test "balanced JSON gate rejects malformed and pathologically nested payloads"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  expect rb_lsp_diag.json_structure_balanced("[{\"line\":1,\"column\":1,\"message\":\"Unknown x\"}]") to be yes
  expect rb_lsp_diag.json_structure_balanced("[{\"line\":1,\"message\":\"unterminated") to be no
  expect rb_lsp_diag.json_structure_balanced("[[{\"line\":1,\"column\":1,\"message\":\"x\"}]]]") to be no
  expect rb_lsp_diag.json_structure_balanced("[]]") to be no
  expect rb_lsp_diag.json_structure_balanced("[]") to be yes
  expect rb_lsp_diag.json_structure_balanced(nothing) to be no
  set deep to ""
  set i to 0
  while i < rb_lsp_diag.max_json_depth() + 1
    set deep to deep + "["
    set i to i + 1
  end
  set i to 0
  while i < rb_lsp_diag.max_json_depth() + 1
    set deep to deep + "]"
    set i to i + 1
  end
  expect rb_lsp_diag.json_structure_balanced(deep) to be no
  expect rb_lsp_diag.diagnostics_from_json(deep, "x") to be []
  set unbalanced_payloads to [
    "[{\"line\":1,\"column\":1,\"message\":\"unterminated",
    "[]]",
    "[{\"line\":1,\"column\":1,\"message\":\"escaped \\\" quote\"}]"
  ]
  expect rb_lsp_diag.diagnostics_from_json(unbalanced_payloads[0], "x") to be []
  expect rb_lsp_diag.diagnostics_from_json(unbalanced_payloads[1], "x") to be []
  expect length(rb_lsp_diag.diagnostics_from_json(unbalanced_payloads[2], "x")) to be 1
  expect json_parse(rb_lsp_diag.publish_raw_json("file:///x", unbalanced_payloads[0], "x", 1)).params.diagnostics to be []
end

test "cap and URI bounds hold for mixed invalid floods and serialized diagnostics"
  import rb_lsp_diag
  import rb_lsp_diag_theorems
  set cap to rb_lsp_diag.max_diagnostics()
  set mixed to []
  set i to 0
  while i < cap + 50
    if i % 2 == 0 then
      append("mixed", { line: "bad", column: 1, message: "Unknown invalid" })
    else
      append("mixed", { line: 1, column: 1, length: 1, message: "Unknown x", hint: "h" })
    end
    set i to i + 1
  end
  // Available records are capped at max_records_scanned(); roughly half are valid.
  set mapped to rb_lsp_diag.map_compiler_errors(mixed, "x")
  expect length(mapped) <= rb_lsp_diag.max_records_scanned() / 2 + 1 to be yes
  expect length(mapped) > 0 to be yes
  for each d in mapped
    expect rb_lsp_diag_theorems.diagnostic_record_well_formed(d, "x") to be yes
  end
  set many_diags to []
  set i to 0
  while i < cap + 20
    append("many_diags", {
      range: { start: { line: 0, character: 0 }, finish: { line: 0, character: 1 } },
      severity: 1,
      code: "RB002",
      source: "redblue",
      message: "Unknown x",
      remedy: "Declare the name or correct its spelling."
    })
    set i to i + 1
  end
  set serialized to json_parse(rb_lsp_diag.publish_params_json("file:///tmp/ctrl\n\"x.rbl", many_diags, 7))
  expect length(serialized.diagnostics) to be cap
  expect serialized.uri to be "file:///tmp/ctrl\n\"x.rbl"
  expect serialized.version to be 7
  expect rb_lsp_diag.sanitize_uri(999999) to be ""
  expect rb_lsp_diag.sanitize_uri("file:///ok") to be "file:///ok"
end
