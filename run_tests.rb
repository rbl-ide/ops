import textmate

test "textmate keyword highlighting"
  expect textmate.is_keyword("set") to be yes
  expect textmate.is_keyword("if") to be yes
  expect textmate.is_keyword("return") to be yes
  expect textmate.is_keyword("greeting") to be no
  expect textmate.classify_token("if") to be "keyword.control.redblue"
  expect textmate.classify_token("greeting") to be "identifier.redblue"
  expect textmate.highlight_token("return") to be "keyword return"
  expect textmate.highlight_token("greeting") to be "greeting"
end

test "textmate line comments"
  expect textmate.is_comment("// a comment") to be yes
  expect textmate.is_comment("    // indented comment") to be yes
  expect textmate.is_comment("say \"hello\"") to be no
end

test "textmate string literals"
  expect textmate.is_string_literal("\"hello\"") to be yes
  expect textmate.is_string_literal("hello") to be no
  expect textmate.is_string_literal("\"") to be no
end

test "textmate string interpolation"
  set marker to "$" + "{"
  set source to "hello " + marker + "name}!"
  expect textmate.has_interpolation(source) to be yes
  expect textmate.has_interpolation("hello name!") to be no
  expect textmate.interpolate(source, "name", "Ada") to be "hello Ada!"
end


test "balanced nested string interpolation and degenerate placeholders"
  set m to "$" + "{"
  expect textmate.is_string_literal("\"pre " + m + "a + " + m + "b}} post\"") to be yes
  expect textmate.has_interpolation("\"pre " + m + "a + " + m + "b}} post\"") to be yes
  expect textmate.is_string_literal("\"" + m + "}") to be no
  expect textmate.is_string_literal("\"pre " + m + "a\"") to be no
  expect textmate.is_string_literal("\"" + m + " name }\"") to be yes
  set toks to textmate.lex_line("\"" + m + "}")
  expect textmate.token_scope(toks[0]) to be "invalid.illegal.redblue"
  set nested to "\"pre " + m + "a + " + m + "b}} post\""
  set joined to ""
  for each tok in textmate.lex_line(nested)
    set joined to joined + textmate.token_text(tok)
  end
  expect joined to be nested
  // Atomic non-simple balanced span: no partial replacement inside.
  expect textmate.interpolate(nested, "b", "B") to be nested
  expect textmate.interpolate_checked(nested, "b", "B") to be "error:missing_placeholder"
end

test "helper boundary nil, empty, unicode whitespace, and max-size guards"
  expect textmate.scan_interpolation_end(nothing, 0) to be -1
  expect textmate.scan_interpolation_end("abc", -1) to be -1
  expect textmate.scan_interpolation_end("abc", 3) to be -1
  expect textmate.simple_interpolation_stop(nothing, 0) to be -1
  expect textmate.simple_interpolation_stop("abc", 99) to be -1
  expect textmate.interpolation_name(nothing, 0, 3) to be ""
  expect textmate.interpolation_name("abc", 2, 1) to be ""
  set ls to textmate.lex_string(nothing, 0)
  expect ls[0] to be -1
  expect length of ls[1] to be 0
  set ls2 to textmate.lex_string("abc", 0)
  expect ls2[0] to be -1
  expect textmate.has_balanced_interpolation_content(nothing, 0, 3) to be no
  expect textmate.has_balanced_interpolation_content("abc", 0, 3) to be no
  expect textmate.is_comment("\u00a0// unicode ws") to be yes
  expect textmate.is_comment("\u2028// line sep") to be yes
  expect textmate.token_scope(nothing) to be "invalid.illegal.redblue"
  expect textmate.token_scope([]) to be "invalid.illegal.redblue"
  expect textmate.token_text(nothing) to be ""
  expect textmate.token_text([]) to be ""
  set body to "a"
  while length of body < textmate.max_input_length()
    set body to body + body
  end
  set at_max to textmate.slice(body, 0, textmate.max_input_length())
  expect length of at_max to be textmate.max_input_length()
  expect textmate.validate_text(at_max) to be "ok"
  expect textmate.validate_text(at_max + "x") to be "error:input_too_large"
  expect textmate.is_identifier(at_max) to be yes
end

print "textmate component tests passed"
