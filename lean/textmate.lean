namespace TextMate

/-!
Lean mirror of `modules/textmate.rbl`.

Shared lexical contract:
* `//` starts a line comment only outside a string; `isLineComment` trims
  surrounding whitespace first.
* Double-quoted strings support `\\`/`\"` escapes and reject unterminated
  strings, trailing garbage, and raw newlines.
* Interpolation is `${identifier}` (a balanced identifier, optional surrounding
  whitespace), is skipped inside comments, and `\${` is escaped. Balanced
  non-empty `${...}` spans are atomic for replacement.
* Identifiers are Unicode-safe: ASCII letters/`_` start, digits continue, and
  non-ASCII non-whitespace, non-control (>= U+00A0) scalars are accepted as
  letters only when not in the shared forbidden table; C0/DEL/C1 controls,
  Unicode whitespace, bidi/format controls, combining marks, and emoji/symbol
  spoofing scalars are rejected.
* `classifyToken` mirrors RBL `classify_token`, which delegates to the shared
  stateful `lex_line` scanner: only single-atom inputs receive a non-invalid
  scope (compound input such as a string with interpolation is invalid).
* HTML/JSON renderers escape at the boundary; `interpolate` validates the
  variable name and performs a non-recursive literal replacement pass.
-/

inductive TokenKind where
  | keyword
  | stringLit
  | interpolation
  | comment
  | source
  | identifier
  | number
  | operator
  | punctuation
  | invalid
  deriving DecidableEq, Repr

def keywords : List String :=
  ["set", "constant", "to", "is", "if", "then", "else", "unless",
   "for", "each", "in", "from", "times", "while", "repeat", "until",
   "break", "skip", "return", "give", "back", "might", "fail", "say",
   "print", "try", "catch", "finally", "and", "or", "not", "mod",
   "yes", "no", "nothing", "module", "import", "export", "as", "test",
   "expect", "object", "has", "can", "this", "extends"]

def maxInputLength : Nat := 65536

def isValidText (s : String) : Bool :=
  s.data.length <= maxInputLength && !(s.data.any (fun c => c.toNat = 0))

def isKeyword (word : String) : Bool :=
  word ∈ keywords

def isWhitespace (c : Char) : Bool :=
  c.toNat = 32 || c.toNat = 9 || c.toNat = 13 || c.toNat = 10 ||
  c.toNat = 0x85 || c.toNat = 0xA0 || c.toNat = 0x1680 ||
  (0x2000 <= c.toNat && c.toNat <= 0x200A) ||
  c.toNat = 0x2028 || c.toNat = 0x2029 ||
  c.toNat = 0x202F || c.toNat = 0x205F || c.toNat = 0x3000

def isAsciiLetter (c : Char) : Bool :=
  (97 <= c.toNat && c.toNat <= 122) || (65 <= c.toNat && c.toNat <= 90)

def isDigit (c : Char) : Bool :=
  48 <= c.toNat && c.toNat <= 57

/-- Codepoint ranges for Unicode format controls, bidi marks, combining
marks, emoji/symbols, punctuation, separators, and non-ASCII digits, matching
`unicode_identifier_forbidden` in `modules/textmate.rbl`. -/
def unicodeIdentifierForbiddenRanges : List (Nat × Nat) :=
  [(160,169), (171,180), (182,185), (187,191), (215,215), (247,247), (706,709), (722,735), (741,747), (749,749), (751,879), (885,885), (894,894), (900,901), (903,903), (1014,1014), (1154,1161), (1370,1375), (1417,1418), (1421,1423), (1425,1479), (1523,1524), (1536,1567), (1611,1645), (1648,1648), (1748,1748), (1750,1773), (1776,1785), (1789,1790), (1792,1805), (1807,1807), (1809,1809), (1840,1866), (1958,1968), (1984,1993), (2027,2035), (2038,2041), (2045,2047), (2070,2073), (2075,2083), (2085,2087), (2089,2093), (2096,2110), (2137,2139), (2142,2142), (2184,2184), (2192,2207), (2250,2307), (2362,2364), (2366,2383), (2385,2391), (2402,2416), (2433,2435), (2492,2492), (2494,2509), (2519,2519), (2530,2531), (2534,2543), (2546,2555), (2557,2558), (2561,2563), (2620,2641), (2662,2673), (2677,2678), (2689,2691), (2748,2748), (2750,2765), (2786,2787), (2790,2801), (2810,2815), (2817,2819), (2876,2876), (2878,2903), (2914,2915), (2918,2928), (2930,2935), (2946,2946), (3006,3021), (3031,3031), (3046,3066), (3072,3076), (3132,3132), (3134,3158), (3170,3171), (3174,3183), (3191,3199), (3201,3204), (3260,3260), (3262,3277), (3285,3286), (3298,3299), (3302,3311), (3315,3315), (3328,3331), (3387,3388), (3390,3405), (3407,3407), (3415,3422), (3426,3427), (3430,3449), (3457,3459), (3530,3551), (3558,3567), (3570,3572), (3633,3633), (3636,3642), (3647,3647), (3655,3675), (3761,3761), (3764,3772), (3784,3790), (3792,3801), (3841,3903), (3953,3975), (3981,3991), (3993,4028), (4030,4044), (4046,4058), (4139,4158), (4160,4175), (4182,4185), (4190,4192), (4194,4196), (4199,4205), (4209,4212), (4226,4237), (4239,4255), (4347,4347), (4957,4988), (5008,5017), (5120,5120), (5741,5742), (5760,5760), (5787,5788), (5867,5872), (5906,5909), (5938,5942), (5970,5971), (6002,6003), (6068,6102), (6104,6107), (6109,6109), (6112,6121), (6128,6137), (6144,6169), (6277,6278), (6313,6313), (6432,6443), (6448,6459), (6464,6464), (6468,6479), (6608,6618), (6622,6655), (6679,6683), (6686,6687), (6741,6793), (6800,6809), (6816,6822), (6824,6829), (6832,6916), (6964,6980), (6990,7042), (7073,7085), (7088,7097), (7142,7155), (7164,7167), (7204,7223), (7227,7241), (7248,7257), (7294,7295), (7360,7367), (7376,7400), (7405,7405), (7412,7412), (7415,7417), (7616,7679), (8125,8125), (8127,8129), (8141,8143), (8157,8159), (8173,8175), (8189,8190), (8192,8304), (8308,8318), (8320,8334), (8352,8384), (8400,8449), (8451,8454), (8456,8457), (8468,8468), (8470,8472), (8478,8483), (8485,8485), (8487,8487), (8489,8489), (8494,8494), (8506,8507), (8512,8516), (8522,8525), (8527,8578), (8581,8587), (8592,9257), (9280,9290), (9312,11263), (11493,11498), (11503,11505), (11513,11519), (11632,11632), (11647,11647), (11744,11822), (11824,11869), (11904,11929), (11931,12019), (12032,12245), (12272,12292), (12295,12336), (12342,12346), (12349,12351), (12441,12444), (12448,12448), (12539,12539), (12688,12703), (12736,12773), (12783,12783), (12800,12830), (12832,13311), (19904,19967), (42128,42182), (42238,42239), (42509,42511), (42528,42537), (42607,42622), (42654,42655), (42726,42743), (42752,42774), (42784,42785), (42889,42890), (43010,43010), (43014,43014), (43019,43019), (43043,43052), (43056,43065), (43124,43127), (43136,43137), (43188,43205), (43214,43225), (43232,43249), (43256,43258), (43260,43260), (43263,43273), (43302,43311), (43335,43347), (43359,43359), (43392,43395), (43443,43469), (43472,43481), (43486,43487), (43493,43493), (43504,43513), (43561,43574), (43587,43587), (43596,43597), (43600,43609), (43612,43615), (43639,43641), (43643,43645), (43696,43696), (43698,43700), (43703,43704), (43710,43711), (43713,43713), (43742,43743), (43755,43761), (43765,43766), (43867,43867), (43882,43883), (44003,44013), (44016,44025), (64286,64286), (64297,64297), (64434,64450), (64830,64847), (64975,64975), (65020,65049), (65056,65106), (65108,65126), (65128,65131), (65279,65279), (65281,65312), (65339,65344), (65371,65381), (65504,65510), (65512,65518), (65529,65533), (65792,65794), (65799,65843), (65847,65934), (65936,65948), (65952,65952), (66000,66045), (66272,66299), (66336,66339), (66369,66369), (66378,66378), (66422,66426), (66463,66463), (66512,66517), (66720,66729), (66927,66927), (67671,67679), (67703,67711), (67751,67759), (67835,67839), (67862,67867), (67871,67871), (67903,67903), (68028,68029), (68032,68047), (68050,68095), (68097,68099), (68101,68102), (68108,68111), (68152,68154), (68159,68168), (68176,68184), (68221,68223), (68253,68255), (68296,68296), (68325,68326), (68331,68342), (68409,68415), (68440,68447), (68472,68479), (68505,68508), (68521,68527), (68858,68863), (68900,68903), (68912,68921), (68928,68937), (68969,68974), (69006,69007), (69216,69246), (69291,69293), (69372,69375), (69405,69414), (69446,69465), (69506,69513), (69573,69579), (69632,69634), (69688,69709), (69714,69744), (69747,69748), (69759,69762), (69808,69826), (69837,69837), (69872,69881), (69888,69890), (69927,69940), (69942,69955), (69957,69958), (70003,70005), (70016,70018), (70067,70080), (70085,70105), (70107,70107), (70109,70111), (70113,70132), (70188,70206), (70209,70209), (70313,70313), (70367,70378), (70384,70393), (70400,70403), (70459,70460), (70462,70468), (70471,70472), (70475,70477), (70487,70487), (70498,70499), (70502,70508), (70512,70516), (70584,70592), (70594,70594), (70597,70597), (70599,70602), (70604,70608), (70610,70610), (70612,70613), (70615,70616), (70625,70626), (70709,70726), (70731,70747), (70749,70750), (70832,70851), (70854,70854), (70864,70873), (71087,71093), (71096,71127), (71132,71133), (71216,71235), (71248,71257), (71264,71276), (71339,71351), (71353,71353), (71360,71369), (71376,71395), (71453,71467), (71472,71487), (71724,71739), (71904,71922), (71984,71989), (71991,71992), (71995,71998), (72000,72000), (72002,72006), (72016,72025), (72145,72151), (72154,72160), (72162,72162), (72164,72164), (72193,72202), (72243,72249), (72251,72263), (72273,72283), (72330,72348), (72350,72354), (72448,72457), (72673,72673), (72688,72697), (72751,72758), (72760,72767), (72769,72773), (72784,72812), (72816,72817), (72850,72871), (72873,72886), (73009,73014), (73018,73018), (73020,73021), (73023,73029), (73031,73031), (73040,73049), (73098,73102), (73104,73105), (73107,73111), (73120,73129), (73459,73464), (73472,73473), (73475,73475), (73524,73530), (73534,73562), (73664,73713), (73727,73727), (74752,74862), (74864,74868), (77809,77810), (78896,78912), (78919,78933), (90398,90425), (92768,92777), (92782,92783), (92864,92873), (92912,92917), (92976,92991), (92996,92997), (93008,93017), (93019,93025), (93549,93561), (93824,93850), (94031,94031), (94033,94087), (94095,94098), (94178,94178), (94180,94180), (94192,94193), (113820,113827), (117760,118009), (118016,118451), (118528,118573), (118576,118598), (118608,118723), (118784,119029), (119040,119078), (119081,119274), (119296,119365), (119488,119507), (119520,119539), (119552,119638), (119648,119672), (120513,120513), (120539,120539), (120571,120571), (120597,120597), (120629,120629), (120655,120655), (120687,120687), (120713,120713), (120745,120745), (120771,120771), (120782,121483), (121499,121503), (121505,121519), (122880,122886), (122888,122904), (122907,122913), (122915,122916), (122918,122922), (123023,123023), (123184,123190), (123200,123209), (123215,123215), (123566,123566), (123628,123641), (123647,123647), (124140,124153), (124398,124399), (124401,124410), (124415,124415), (125127,125142), (125252,125258), (125264,125273), (125278,125279), (126065,126132), (126209,126269), (126704,126705), (126976,129938), (129940,130041), (917505,917505), (917536,917631), (917760,917999)]

def isUnicodeIdentifierForbidden (c : Char) : Bool :=
  let n := c.toNat
  unicodeIdentifierForbiddenRanges.any (fun r => r.1 <= n && n <= r.2)

def isIdentifierStart (c : Char) : Bool :=
  c = '_' || isAsciiLetter c ||
    (0xA0 <= c.toNat && !isWhitespace c && !isUnicodeIdentifierForbidden c)

def isIdentifierPart (c : Char) : Bool :=
  isIdentifierStart c || isDigit c

def isIdentifier (s : String) : Bool :=
  isValidText s &&
    (match s.data with
     | [] => false
     | c :: rest => isIdentifierStart c && rest.all isIdentifierPart)

def isNumber (s : String) : Bool :=
  isValidText s &&
    (match s.data with
     | [] => false
     | _ =>
      let rec go : List Char -> Bool -> Bool -> Bool
        | [], seenDigit, _ => seenDigit
        | c :: rest, seenDigit, seenDot =>
            if isDigit c then go rest true seenDot
            else if c = '.' && !seenDot && seenDigit then go rest seenDigit true
            else false
      go s.data false false)

def isOperatorChar (c : Char) : Bool :=
  c = '+' || c = '-' || c = '*' || c = '/' || c = '%' || c = '=' ||
  c = '<' || c = '>' || c = '!' || c = '&' || c = '|' || c = '^' ||
  c = '~' || c = '?'

def isPunctuationChar (c : Char) : Bool :=
  c = '(' || c = ')' || c = '[' || c = ']' || c = '{' || c = '}' ||
  c = ',' || c = '.' || c = ';' || c = ':'

/-- Character-level flatMap helper (the bundled core library does not expose
`List.flatMap`). -/
def flatMapChars (f : Char -> List Char) : List Char -> List Char
  | [] => []
  | c :: cs => f c ++ flatMapChars f cs

def trimCharsFront : List Char -> List Char
  | c :: cs => if isWhitespace c then trimCharsFront cs else c :: cs
  | [] => []

def trimLine (s : String) : String :=
  String.mk ((trimCharsFront (trimCharsFront s.data).reverse).reverse)

def isLineComment (line : String) : Bool :=
  isValidText line &&
    (match (trimLine line).data with
     | '/' :: '/' :: _ => true
     | _ => false)

/-- Simple `${identifier}` stop (linear). Returns remaining chars after `}`. -/
def scanSimpleInterpEnd : List Char -> Option (List Char)
  | [] => none
  | cs =>
      let rec skipWs : List Char -> List Char
        | c :: rest => if isWhitespace c then skipWs rest else c :: rest
        | [] => []
      let rec takeIdent : List Char -> List Char -> Option (List Char × List Char)
        | [], acc => if acc.isEmpty then none else some (acc.reverse, [])
        | c :: rest, acc =>
            if isIdentifierPart c then takeIdent rest (c :: acc)
            else if acc.isEmpty then none else some (acc.reverse, c :: rest)
      let afterWs := skipWs cs
      match takeIdent afterWs [] with
      | none => none
      | some (nameChars, rem) =>
          if !isIdentifier (String.mk nameChars) then none
          else
            let rem2 := skipWs rem
            match rem2 with
            | '}' :: tail => some tail
            | _ => none

/-- Balanced `${...}` scan from just after `${`. Returns inner text and the
remaining stream after the matching `}`, or none when unbalanced/unterminated.
Quotes and escapes inside expressions are respected; nested braces increase
depth. -/
def scanInterp (depth : Nat) (inString escaped inComment : Bool) :
    List Char -> Option (List Char × List Char)
  | [] => none
  | c :: rest =>
      if inComment then
        if c = '\n' || c = '\r' then
          match scanInterp depth false false false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
        else
          match scanInterp depth false false true rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
      else if inString then
        if c = '\n' || c = '\r' then none
        else if escaped then
          match scanInterp depth true false false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
        else if c = '\\' then
          match scanInterp depth true true false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
        else if c = '"' then
          match scanInterp depth false false false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
        else
          match scanInterp depth true false false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
      else
        if c = '\\' then
          match rest with
          | d :: rest2 =>
              match scanInterp depth false false false rest2 with
              | some (inner, rem) => some (c :: d :: inner, rem)
              | none => none
          | [] => none
        else if c = '"' then
          match scanInterp depth true false false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
        else if c = '/' then
          match rest with
          | '/' :: _ =>
              match scanInterp depth false false true rest with
              | some (inner, rem) => some (c :: inner, rem)
              | none => none
          | _ =>
              match scanInterp depth false false false rest with
              | some (inner, rem) => some (c :: inner, rem)
              | none => none
        else if c = '{' then
          match scanInterp (depth + 1) false false false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none
        else if c = '}' then
          if depth = 1 then some ([], rest)
          else
            match scanInterp (depth - 1) false false false rest with
            | some (inner, rem) => some (c :: inner, rem)
            | none => none
        else
          match scanInterp depth false false false rest with
          | some (inner, rem) => some (c :: inner, rem)
          | none => none

/-- String-literal scanner with escape parity and balanced interpolation.
`none` means invalid or unterminated; `some true` requires a closing quote
exactly at end of input. Interpolation inside strings must be balanced and
non-empty (`${}` is rejected), matching `is_string_literal` in
`modules/textmate.rbl`. -/
def scanStringLiteralAux : List Char -> Bool -> Option Bool
  | [], _ => none
  | c :: rest, escaped =>
      if c = '\n' || c = '\r' then none
      else if escaped then scanStringLiteralAux rest false
      else if c = '\\' then scanStringLiteralAux rest true
      else if c = '"' then
        if rest.isEmpty then some true else none
      else if c = '$' then
        match rest with
        | '{' :: after =>
            match scanInterp 1 false false false after with
            | some (inner, rem) =>
                if (trimLine (String.mk inner)).data.isEmpty then none
                else scanStringLiteralAux rem false
            | none => none
        | _ => scanStringLiteralAux rest false
      else scanStringLiteralAux rest false

def isStringLiteral (s : String) : Bool :=
  isValidText s &&
    (match s.data with
     | '"' :: rest => scanStringLiteralAux rest false = some true
     | _ => false)

def validInterpolation (inner : List Char) : Bool :=
  isIdentifier (trimLine (String.mk inner))

/-- Stateful scanner for a valid `${identifier}` outside comments/escapes.
Line comments end at newline, matching `modules/textmate.rbl`. -/
def hasInterpolationAux : Bool -> Bool -> Bool -> List Char -> Bool
  | _, _, _, [] => false
  | escaped, inString, inComment, c :: rest =>
      if inComment then
        if c = '\n' || c = '\r' then
          hasInterpolationAux false false false rest
        else
          hasInterpolationAux false false true rest
      else if escaped then hasInterpolationAux false inString false rest
      else if c = '\\' then hasInterpolationAux true inString false rest
      else if inString then
        if c = '\n' || c = '\r' then hasInterpolationAux false false false rest
        else if c = '"' then hasInterpolationAux false false false rest
        else if c = '$' then
          match rest with
          | '{' :: after =>
              match scanInterp 1 false false false after with
              | some (inner, rem) =>
                  if validInterpolation inner then true
                  else hasInterpolationAux false true false rem
              | none => hasInterpolationAux false true false rest
          | _ => hasInterpolationAux false true false rest
        else hasInterpolationAux false true false rest
      else if c = '/' then
        match rest with
        | '/' :: _ => hasInterpolationAux false false true rest
        | _ => hasInterpolationAux false false false rest
      else if c = '"' then hasInterpolationAux false true false rest
      else if c = '$' then
        match rest with
        | '{' :: after =>
            match scanInterp 1 false false false after with
            | some (inner, rem) =>
                if validInterpolation inner then true
                else hasInterpolationAux false false false rem
            | none => hasInterpolationAux false false false rest
        | _ => hasInterpolationAux false false false rest
      else hasInterpolationAux false false false rest

/-- Balanced, non-empty interpolation span scanner (lexical span presence).
This matches RBL `has_interpolation`/`lex_line` span detection: any balanced
non-empty `${...}` outside comments/escapes counts, even when the inner form is
not a simple identifier. Replacement remains identifier-only via
`validInterpolation`/`interpolate`. -/
def hasInterpolationSpanAux : Bool -> Bool -> Bool -> List Char -> Bool
  | _, _, _, [] => false
  | escaped, inString, inComment, c :: rest =>
      if inComment then
        if c = '\n' || c = '\r' then
          hasInterpolationSpanAux false false false rest
        else
          hasInterpolationSpanAux false false true rest
      else if escaped then hasInterpolationSpanAux false inString false rest
      else if c = '\\' then hasInterpolationSpanAux true inString false rest
      else if inString then
        if c = '\n' || c = '\r' then hasInterpolationSpanAux false false false rest
        else if c = '"' then hasInterpolationSpanAux false false false rest
        else if c = '$' then
          match rest with
          | '{' :: after =>
              match scanInterp 1 false false false after with
              | some (inner, rem) =>
                  if !(trimLine (String.mk inner)).data.isEmpty then true
                  else hasInterpolationSpanAux false true false rem
              | none => hasInterpolationSpanAux false true false rest
          | _ => hasInterpolationSpanAux false true false rest
        else hasInterpolationSpanAux false true false rest
      else if c = '/' then
        match rest with
        | '/' :: _ => hasInterpolationSpanAux false false true rest
        | _ => hasInterpolationSpanAux false false false rest
      else if c = '"' then hasInterpolationSpanAux false true false rest
      else if c = '$' then
        match rest with
        | '{' :: after =>
            match scanInterp 1 false false false after with
            | some (inner, rem) =>
                if !(trimLine (String.mk inner)).data.isEmpty then true
                else hasInterpolationSpanAux false false false rem
            | none => hasInterpolationSpanAux false false false rest
        | _ => hasInterpolationSpanAux false false false rest
      else hasInterpolationSpanAux false false false rest

def hasInterpolationSpan (text : String) : Bool :=
  isValidText text &&
    hasInterpolationSpanAux false false false text.data

def hasInterpolation (text : String) : Bool :=
  -- RBL-aligned span predicate: any balanced non-empty ${...} outside comments.
  hasInterpolationSpan text

def hasSimpleInterpolation (text : String) : Bool :=
  isValidText text &&
    hasInterpolationAux false false false text.data

/-- True when the entire input is exactly one balanced, non-empty `${...}`
span, matching the single `meta.interpolation.redblue` token emitted by RBL
`lex_line`. -/
def isInterpolationAtom (word : String) : Bool :=
  isValidText word &&
    match word.data with
    | '$' :: '{' :: after =>
        match scanInterp 1 false false false after with
        | some (inner, rem) => rem.isEmpty && !(trimLine (String.mk inner)).data.isEmpty
        | none => false
    | _ => false

def isNumberWord (word : String) : Bool :=
  isValidText word && isNumber word

/-- Single-atom classification aligned with RBL `classify_token` (delegated to
`lex_line`): comments, whitespace-only source, plain string literals, complete
interpolation spans, keywords, numbers, identifiers, operators, and
punctuation; all compound/invalid inputs are `TokenKind.invalid`. -/
def classifyToken (word : String) : TokenKind :=
  if !isValidText word || word.data.isEmpty then TokenKind.invalid
  else if isLineComment word && !(word.data.any (fun c => c = '\n' || c = '\r')) then
    TokenKind.comment
  else if word.data.all isWhitespace then TokenKind.source
  else if isStringLiteral word && !hasInterpolationSpan word then TokenKind.stringLit
  else if isInterpolationAtom word then TokenKind.interpolation
  else if isKeyword word then TokenKind.keyword
  else if isNumber word then TokenKind.number
  else if isIdentifier word then TokenKind.identifier
  else if word.data.length = 1 &&
      (match word.data with | c :: _ => isOperatorChar c | [] => false) then
    TokenKind.operator
  else if word.data.length = 1 &&
      (match word.data with | c :: _ => isPunctuationChar c | [] => false) then
    TokenKind.punctuation
  else TokenKind.invalid

/-- Boundary escaping: emitted chars never include HTML metacharacters. -/
def escapeHtmlChar (c : Char) : List Char :=
  if c = '&' then "&amp;".data
  else if c = '<' then "&lt;".data
  else if c = '>' then "&gt;".data
  else if c = '"' then "&quot;".data
  else if c = '\'' then "&#39;".data
  else [c]

def htmlEscape (s : String) : String :=
  String.mk (flatMapChars escapeHtmlChar s.data)

/-- 4-bit lowercase hex digit helper used by JSON control escaping. -/
def hexDigit (n : Nat) : Char :=
  match n with
  | 0 => '0' | 1 => '1' | 2 => '2' | 3 => '3'
  | 4 => '4' | 5 => '5' | 6 => '6' | 7 => '7'
  | 8 => '8' | 9 => '9' | 10 => 'a' | 11 => 'b'
  | 12 => 'c' | 13 => 'd' | 14 => 'e' | 15 => 'f'
  | _ => '0'

def hex4 (n : Nat) : List Char :=
  [hexDigit (n / 4096), hexDigit ((n / 256) % 16),
   hexDigit ((n / 16) % 16), hexDigit (n % 16)]

/-- JSON/script embedding escaping. Mirrors `json_escape_char` in
`modules/textmate.rbl`: short escapes for the common C0 controls, `\uXXXX`
for every remaining C0 control, U+2028/U+2029 line separators, and HTML
script-breaking `<`, `>`, `&`. -/
def jsonEscapeChar (c : Char) : List Char :=
  if c = '"' then "\\\"".data
  else if c = '\\' then "\\\\".data
  else if c = '\n' then "\\n".data
  else if c = '\r' then "\\r".data
  else if c = '\t' then "\\t".data
  else if c.toNat = 0x08 then "\\b".data
  else if c.toNat = 0x0C then "\\f".data
  else if c.toNat < 0x20 then "\\u".data ++ hex4 c.toNat
  else if c.toNat = 0x2028 then "\\u2028".data
  else if c.toNat = 0x2029 then "\\u2029".data
  else if c = '<' then "\\u003c".data
  else if c = '>' then "\\u003e".data
  else if c = '&' then "\\u0026".data
  else [c]

def jsonEscape (s : String) : String :=
  String.mk (flatMapChars jsonEscapeChar s.data)

/-- Single-pass literal interpolation matching the RBL scanner: comments and
escaped `\${` are preserved; matched placeholders are replaced with the literal
value without rescanning inserted text. Fuel guarantees totality. -/
def interpolate (source varName value : String) : Option String :=
  if !isIdentifier varName || !isValidText source || !isValidText value then none
  else
    let rec go (fuel : Nat) (replaced : Bool)
        (escaped inString inComment : Bool) :
        List Char -> List Char -> Bool × List Char :=
      fun chars acc =>
        match fuel with
        | 0 => (replaced, acc.reverse)
        | fuel + 1 =>
            match chars with
            | [] => (replaced, acc.reverse)
            | c :: rest =>
                if inComment then
                  if c = '\n' || c = '\r' then
                    go fuel replaced false false false rest (c :: acc)
                  else go fuel replaced false false true rest (c :: acc)
                else if escaped then go fuel replaced false inString false rest (c :: acc)
                else if c = '\\' then go fuel replaced true inString false rest (c :: acc)
                else if inString then
                  if c = '\n' || c = '\r' then go fuel replaced false false false rest (c :: acc)
                  else if c = '"' then go fuel replaced false false false rest (c :: acc)
                  else if c = '$' then
                    match rest with
                    | '{' :: after =>
                        match scanInterp 1 false false false after with
                        | some (inner, rem) =>
                            if validInterpolation inner &&
                                trimLine (String.mk inner) = varName then
                              go fuel true false true false rem (value.data.reverse ++ acc)
                            else if validInterpolation inner then
                              go fuel replaced false true false rest (c :: acc)
                            else
                              go fuel replaced false true false rem
                                ('}' :: inner.reverse ++ '{' :: c :: acc)
                        | none => go fuel replaced false true false rest (c :: acc)
                    | _ => go fuel replaced false true false rest (c :: acc)
                  else go fuel replaced false true false rest (c :: acc)
                else if c = '/' then
                  match rest with
                  | '/' :: _ => go fuel replaced false false true rest (c :: acc)
                  | _ => go fuel replaced false false false rest (c :: acc)
                else if c = '"' then go fuel replaced false true false rest (c :: acc)
                else if c = '$' then
                  match rest with
                  | '{' :: after =>
                      match scanInterp 1 false false false after with
                      | some (inner, rem) =>
                          if validInterpolation inner &&
                              trimLine (String.mk inner) = varName then
                            go fuel true false false false rem (value.data.reverse ++ acc)
                          else if validInterpolation inner then
                            go fuel replaced false false false rest (c :: acc)
                          else
                            go fuel replaced false false false rem
                              ('}' :: inner.reverse ++ '{' :: c :: acc)
                      | none => go fuel replaced false false false rest (c :: acc)
                  | _ => go fuel replaced false false false rest (c :: acc)
                else go fuel replaced false false false rest (c :: acc)
    let result := go (source.data.length + 1) false false false false source.data []
    if result.1 && result.2.length <= maxInputLength then
      some (String.mk result.2)
    else none

structure Token where
  scope : String
  text : String
  deriving DecidableEq, Repr

def renderTokensHtml (tokens : List Token) : String :=
  String.intercalate "" (tokens.map fun t =>
    "<span class=\"" ++ htmlEscape t.scope ++ "\">" ++ htmlEscape t.text ++ "</span>")

def renderTokensJson (tokens : List Token) : String :=
  "[" ++ String.intercalate "," (tokens.map fun t =>
    "{\"scope\":\"" ++ jsonEscape t.scope ++ "\",\"text\":\"" ++ jsonEscape t.text ++ "\"}") ++ "]"

/-! ## General correctness properties -/

theorem isStringLiteral_spec (s : String) :
    isStringLiteral s = true <->
      isValidText s = true ∧
      ∃ rest, s.data = '"' :: rest ∧
        scanStringLiteralAux rest false = some true := by
  unfold isStringLiteral
  by_cases hv : isValidText s = true
  · simp only [hv, Bool.true_and]
    cases hd : s.data with
    | nil => simp [hd]
    | cons c cs =>
        by_cases hc : c = '"'
        · subst hc
          simp [hd]
        · simp [hd, hc]
  · simp [hv]

theorem isStringLiteral_requires_two_chars (s : String)
    (h : isStringLiteral s = true) : 2 <= s.data.length := by
  rw [isStringLiteral_spec] at h
  rcases h with ⟨_, rest, hrest, hscan⟩
  cases rest with
  | nil => simp [scanStringLiteralAux] at hscan
  | cons c cs =>
      rw [hrest]
      simp

theorem isStringLiteral_head_quote (s : String)
    (h : isStringLiteral s = true) : ∃ rest, s.data = '"' :: rest := by
  rw [isStringLiteral_spec] at h
  rcases h with ⟨_, rest, hrest, _⟩
  exact ⟨rest, hrest⟩

theorem isLineComment_requires_double_slash (s : String)
    (h : isLineComment s = true) :
    ∃ rest, (trimLine s).data = '/' :: '/' :: rest := by
  unfold isLineComment at h
  have hm :
      (match (trimLine s).data with
       | '/' :: '/' :: _ => true
       | _ => false) = true := by
    by_cases hv : isValidText s = true
    · simp [hv] at h
      exact h
    · simp [hv] at h
  cases hd : (trimLine s).data with
  | nil => simp [hd] at hm
  | cons c cs =>
      cases cs with
      | nil => simp [hd] at hm
      | cons d ds =>
          by_cases hc : c = '/'
          · by_cases hdd : d = '/'
            · simp [hd, hc, hdd]
            · simp [hd, hc, hdd] at hm
          · simp [hd, hc] at hm

theorem comment_ends_at_newline (rest : List Char) :
    hasInterpolationAux false false false ('/' :: '/' :: '\n' :: rest) =
      hasInterpolationAux false false false rest := by
  simp [hasInterpolationAux]

theorem htmlEscapeChar_no_lt (c : Char) :
    ('<' : Char) ∉ escapeHtmlChar c := by
  by_cases h0 : c = '&' <;> by_cases h1 : c = '<' <;>
    by_cases h2 : c = '>' <;> by_cases h3 : c = '"' <;>
    by_cases h4 : c = '\'' <;> simp_all [escapeHtmlChar, eq_comm]

theorem htmlEscapeChar_no_gt (c : Char) :
    ('>' : Char) ∉ escapeHtmlChar c := by
  by_cases h0 : c = '&' <;> by_cases h1 : c = '<' <;>
    by_cases h2 : c = '>' <;> by_cases h3 : c = '"' <;>
    by_cases h4 : c = '\'' <;> simp_all [escapeHtmlChar, eq_comm]

theorem htmlEscapeChar_no_quote (c : Char) :
    ('"' : Char) ∉ escapeHtmlChar c := by
  by_cases h0 : c = '&' <;> by_cases h1 : c = '<' <;>
    by_cases h2 : c = '>' <;> by_cases h3 : c = '"' <;>
    by_cases h4 : c = '\'' <;> simp_all [escapeHtmlChar, eq_comm]

theorem flatMapChars_not_mem (f : Char -> List Char) (y : Char)
    (hf : ∀ c, y ∉ f c) :
    ∀ (xs : List Char), y ∉ flatMapChars f xs
  | [], hmem => by simp [flatMapChars] at hmem
  | c :: cs, hmem => by
      simp [flatMapChars] at hmem
      rcases hmem with hm | hm
      · exact hf c hm
      · exact flatMapChars_not_mem f y hf cs hm

theorem html_escape_never_emits_lt (s : String) :
    ('<' : Char) ∉ (htmlEscape s).data := by
  intro hmem
  change ('<' : Char) ∈ flatMapChars escapeHtmlChar s.data at hmem
  exact flatMapChars_not_mem escapeHtmlChar '<'
    (fun c hc => htmlEscapeChar_no_lt c hc) s.data hmem

theorem html_escape_never_emits_gt (s : String) :
    ('>' : Char) ∉ (htmlEscape s).data := by
  intro hmem
  change ('>' : Char) ∈ flatMapChars escapeHtmlChar s.data at hmem
  exact flatMapChars_not_mem escapeHtmlChar '>'
    (fun c hc => htmlEscapeChar_no_gt c hc) s.data hmem

theorem html_escape_never_emits_quote (s : String) :
    ('"' : Char) ∉ (htmlEscape s).data := by
  intro hmem
  change ('"' : Char) ∈ flatMapChars escapeHtmlChar s.data at hmem
  exact flatMapChars_not_mem escapeHtmlChar '"'
    (fun c hc => htmlEscapeChar_no_quote c hc) s.data hmem

theorem hexDigit_ne_lt (n : Nat) :
    ('<' : Char) ∉ [hexDigit n] := by
  unfold hexDigit
  split <;> decide

theorem hexDigit_ne_gt (n : Nat) :
    ('>' : Char) ∉ [hexDigit n] := by
  unfold hexDigit
  split <;> decide

theorem hexDigit_ne_amp (n : Nat) :
    ('&' : Char) ∉ [hexDigit n] := by
  unfold hexDigit
  split <;> decide

theorem hexDigit_ne_newline (n : Nat) :
    ('\n' : Char) ∉ [hexDigit n] := by
  unfold hexDigit
  split <;> decide

theorem hex4_ne_lt (n : Nat) :
    ('<' : Char) ∉ hex4 n := by
  simp [hex4, hexDigit_ne_lt]

theorem hex4_ne_gt (n : Nat) :
    ('>' : Char) ∉ hex4 n := by
  simp [hex4, hexDigit_ne_gt]

theorem hex4_ne_amp (n : Nat) :
    ('&' : Char) ∉ hex4 n := by
  simp [hex4, hexDigit_ne_amp]

theorem hex4_ne_newline (n : Nat) :
    ('\n' : Char) ∉ hex4 n := by
  simp [hex4, hexDigit_ne_newline]

theorem jsonEscapeChar_no_lt (c : Char) :
    ('<' : Char) ∉ jsonEscapeChar c := by
  by_cases h0 : c = '"' <;> by_cases h1 : c = '\\' <;>
    by_cases h2 : c = '\n' <;> by_cases h3 : c = '\r' <;>
    by_cases h4 : c = '\t' <;> by_cases h5 : c.toNat = 0x08 <;>
    by_cases h6 : c.toNat = 0x0C <;> by_cases h7 : c.toNat < 0x20 <;>
    by_cases h8 : c.toNat = 0x2028 <;> by_cases h9 : c.toNat = 0x2029 <;>
    by_cases h10 : c = '<' <;> by_cases h11 : c = '>' <;>
    by_cases h12 : c = '&' <;>
    simp_all [jsonEscapeChar, hex4_ne_lt, eq_comm]

theorem jsonEscapeChar_no_newline (c : Char) :
    ('\n' : Char) ∉ jsonEscapeChar c := by
  by_cases h0 : c = '"' <;> by_cases h1 : c = '\\' <;>
    by_cases h2 : c = '\n' <;> by_cases h3 : c = '\r' <;>
    by_cases h4 : c = '\t' <;> by_cases h5 : c.toNat = 0x08 <;>
    by_cases h6 : c.toNat = 0x0C <;> by_cases h7 : c.toNat < 0x20 <;>
    by_cases h8 : c.toNat = 0x2028 <;> by_cases h9 : c.toNat = 0x2029 <;>
    by_cases h10 : c = '<' <;> by_cases h11 : c = '>' <;>
    by_cases h12 : c = '&' <;>
    simp_all [jsonEscapeChar, hex4_ne_newline, eq_comm]

theorem json_escape_never_emits_lt (s : String) :
    ('<' : Char) ∉ (jsonEscape s).data := by
  intro hmem
  change ('<' : Char) ∈ flatMapChars jsonEscapeChar s.data at hmem
  exact flatMapChars_not_mem jsonEscapeChar '<'
    (fun c hc => jsonEscapeChar_no_lt c hc) s.data hmem

theorem json_escape_never_emits_newline (s : String) :
    ('\n' : Char) ∉ (jsonEscape s).data := by
  intro hmem
  change ('\n' : Char) ∈ flatMapChars jsonEscapeChar s.data at hmem
  exact flatMapChars_not_mem jsonEscapeChar '\n'
    (fun c hc => jsonEscapeChar_no_newline c hc) s.data hmem

theorem identifier_rejects_empty : isIdentifier "" = false := by
  simp [isIdentifier]

theorem identifier_rejects_digit_start (c : Char) (rest : List Char)
    (h : isDigit c = true) : isIdentifier (String.mk (c :: rest)) = false := by
  have hc_ne : c ≠ '_' := by
    intro hc
    subst hc
    unfold isDigit at h
    simp at h
  have hnot : isIdentifierStart c = false := by
    unfold isIdentifierStart
    unfold isDigit at h
    unfold isAsciiLetter
    unfold isWhitespace
    simp at h
    simp [hc_ne]
    omega
  simp [isIdentifier, hnot]

theorem interpolate_rejects_invalid_variable (source varName value : String)
    (h : isIdentifier varName = false) :
    interpolate source varName value = none := by
  simp [interpolate, h]

/-- Invalid sources are rejected before scanning; missing placeholders and
oversized replacements also return `none` rather than a partial result. -/
theorem interpolate_rejects_invalid_source (source varName value : String)
    (h : isValidText source = false) :
    interpolate source varName value = none := by
  simp [interpolate, h]

theorem interpolate_rejects_invalid_value (source varName value : String)
    (h : isValidText value = false) :
    interpolate source varName value = none := by
  simp [interpolate, h]

/-- An escaped marker skips the `$`: the state machine marks the `$` as
escaped, so no placeholder is opened at that position. -/
theorem escaped_marker_skips_dollar (rest : List Char) :
    hasInterpolationAux false false false ('\\' :: '$' :: rest) =
      hasInterpolationAux false false false rest := by
  simp [hasInterpolationAux]

theorem escaped_marker_skips_dollar_span (rest : List Char) :
    hasInterpolationSpanAux false false false ('\\' :: '$' :: rest) =
      hasInterpolationSpanAux false false false rest := by
  simp [hasInterpolationSpanAux]

theorem comment_line_ends_at_newline_span (rest : List Char) :
    hasInterpolationSpanAux false false false ('/' :: '/' :: '\n' :: rest) =
      hasInterpolationSpanAux false false false rest := by
  simp [hasInterpolationSpanAux]

theorem comment_line_ends_at_cr_span (rest : List Char) :
    hasInterpolationSpanAux false false false ('/' :: '/' :: '\r' :: rest) =
      hasInterpolationSpanAux false false false rest := by
  simp [hasInterpolationSpanAux]

theorem string_newline_terminates_span_scan (rest : List Char) :
    hasInterpolationSpanAux false true false ('\n' :: rest) =
      hasInterpolationSpanAux false false false rest := by
  simp [hasInterpolationSpanAux]

theorem escaped_in_string_skips_span (c : Char) (rest : List Char) :
    hasInterpolationSpanAux true true false (c :: rest) =
      hasInterpolationSpanAux false true false rest := by
  simp [hasInterpolationSpanAux]

theorem jsonEscapeChar_no_gt (c : Char) :
    ('>' : Char) ∉ jsonEscapeChar c := by
  by_cases h0 : c = '"' <;> by_cases h1 : c = '\\' <;>
    by_cases h2 : c = '\n' <;> by_cases h3 : c = '\r' <;>
    by_cases h4 : c = '\t' <;> by_cases h5 : c.toNat = 0x08 <;>
    by_cases h6 : c.toNat = 0x0C <;> by_cases h7 : c.toNat < 0x20 <;>
    by_cases h8 : c.toNat = 0x2028 <;> by_cases h9 : c.toNat = 0x2029 <;>
    by_cases h10 : c = '<' <;> by_cases h11 : c = '>' <;>
    by_cases h12 : c = '&' <;>
    simp_all [jsonEscapeChar, hex4_ne_lt, eq_comm]

theorem jsonEscapeChar_no_amp (c : Char) :
    ('&' : Char) ∉ jsonEscapeChar c := by
  by_cases h0 : c = '"' <;> by_cases h1 : c = '\\' <;>
    by_cases h2 : c = '\n' <;> by_cases h3 : c = '\r' <;>
    by_cases h4 : c = '\t' <;> by_cases h5 : c.toNat = 0x08 <;>
    by_cases h6 : c.toNat = 0x0C <;> by_cases h7 : c.toNat < 0x20 <;>
    by_cases h8 : c.toNat = 0x2028 <;> by_cases h9 : c.toNat = 0x2029 <;>
    by_cases h10 : c = '<' <;> by_cases h11 : c = '>' <;>
    by_cases h12 : c = '&' <;>
    simp_all [jsonEscapeChar, hex4_ne_lt, eq_comm]

theorem json_escape_never_emits_gt (s : String) :
    ('>' : Char) ∉ (jsonEscape s).data := by
  intro hmem
  change ('>' : Char) ∈ flatMapChars jsonEscapeChar s.data at hmem
  exact flatMapChars_not_mem jsonEscapeChar '>'
    (fun c hc => jsonEscapeChar_no_gt c hc) s.data hmem

theorem json_escape_never_emits_amp (s : String) :
    ('&' : Char) ∉ (jsonEscape s).data := by
  intro hmem
  change ('&' : Char) ∈ flatMapChars jsonEscapeChar s.data at hmem
  exact flatMapChars_not_mem jsonEscapeChar '&'
    (fun c hc => jsonEscapeChar_no_amp c hc) s.data hmem

theorem isValidText_rejects_nul (s : String)
    (h : s.data.any (fun c => c.toNat = 0) = true) :
    isValidText s = false := by
  simp [isValidText, h]

theorem isValidText_rejects_oversize (s : String)
    (h : maxInputLength < s.data.length) :
    isValidText s = false := by
  unfold isValidText
  have hle : (s.data.length <= maxInputLength) = false := by
    simp [Nat.le_iff_lt_or_eq]
    omega
  simp [hle]

theorem htmlEscapeChar_no_amp_raw (c : Char) (hne : c ≠ '&') :
    ('&' : Char) ∈ escapeHtmlChar c -> c = '&' := by
  intro hm
  by_cases h1 : c = '<' <;> by_cases h2 : c = '>' <;>
    by_cases h3 : c = '"' <;> by_cases h4 : c = '\'' <;>
    simp_all [escapeHtmlChar]

theorem classifyToken_invalid_on_bad_text (s : String)
    (h : isValidText s = false) : classifyToken s = TokenKind.invalid := by
  simp [classifyToken, h]

theorem classifyToken_invalid_on_empty :
    classifyToken "" = TokenKind.invalid := by
  simp [classifyToken, isValidText, maxInputLength]

theorem interpolate_missing_placeholder_example :
    interpolate "hello name" "name" "Ada" = none := by
  native_decide

theorem interpolate_invalid_variable_example :
    interpolate "hello ${name}" "1bad" "Ada" = none := by
  native_decide

theorem hasInterpolationSpan_detects_balanced :
    hasInterpolationSpan "x ${a + b} y" = true := by
  native_decide

theorem hasInterpolationSpan_ignores_comment :
    hasInterpolationSpan "// ${name}" = false := by
  native_decide

theorem hasInterpolationSpan_ignores_escaped :
    hasInterpolationSpan "\\${name}" = false := by
  native_decide

theorem hasSimpleInterpolation_requires_identifier :
    hasSimpleInterpolation "${a + b}" = false := by
  native_decide

theorem hasSimpleInterpolation_accepts_identifier :
    hasSimpleInterpolation "${name}" = true := by
  native_decide

theorem isIdentifier_unicode_example :
    isIdentifier "变量" = true := by
  native_decide

theorem isIdentifier_rejects_space :
    isIdentifier "a b" = false := by
  native_decide

theorem json_escape_example_script_breakout :
    jsonEscape "</script>" = "\\u003c/script\\u003e" := by
  native_decide

theorem html_escape_example_script_breakout :
    htmlEscape "<script>" = "&lt;script&gt;" := by
  native_decide

theorem interpolate_literal_no_reexpansion_example :
    interpolate "${a}-${b}" "a" "${b}" = some "${b}-${b}" := by
  native_decide

/-- Balanced non-simple interpolation spans are atomic: replacement never
mutates a placeholder nested inside an expression scaffold, matching
`find_interpolation_spans`/`interpolate_checked` in `modules/textmate.rbl`. -/
theorem interpolate_nested_span_atomic_example :
    interpolate "${a + ${b}}" "b" "B" = none := by
  native_decide

theorem hasInterpolationSpan_unbalanced_outer_ignores_inner :
    hasInterpolationSpan "${ ${b}" = false := by
  native_decide

/-- A backslash inside an expression escapes the following brace, matching the
shared scanner in `modules/textmate.rbl`. -/
theorem hasInterpolationSpan_escaped_brace_example :
    hasInterpolationSpan "${a\\}}" = true := by
  native_decide

theorem hasInterpolationSpan_escaped_brace_unclosed_example :
    hasInterpolationSpan "${a\\}" = false := by
  native_decide

/-- General input-bound contract: any scalar string within `maxInputLength`
that contains no NUL is valid; malformed UTF-8 must be rejected by the host
before a `String` is constructed. -/
theorem isValidText_allows_valid (s : String)
    (hlen : s.data.length <= maxInputLength)
    (hnul : s.data.any (fun c => c.toNat = 0) = false) :
    isValidText s = true := by
  simp [isValidText, hlen, hnul]

theorem htmlEscapeChar_no_apostrophe (c : Char) :
    ('\'' : Char) ∉ escapeHtmlChar c := by
  by_cases h0 : c = '&' <;> by_cases h1 : c = '<' <;>
    by_cases h2 : c = '>' <;> by_cases h3 : c = '"' <;>
    by_cases h4 : c = '\'' <;> simp_all [escapeHtmlChar, eq_comm]

theorem html_escape_never_emits_apostrophe (s : String) :
    ('\'' : Char) ∉ (htmlEscape s).data := by
  intro hmem
  change ('\'' : Char) ∈ flatMapChars escapeHtmlChar s.data at hmem
  exact flatMapChars_not_mem escapeHtmlChar '\''
    (fun c hc => htmlEscapeChar_no_apostrophe c hc) s.data hmem

theorem hexDigit_ne_cr (n : Nat) :
    ('\r' : Char) ∉ [hexDigit n] := by
  unfold hexDigit
  split <;> decide

theorem hex4_ne_cr (n : Nat) :
    ('\r' : Char) ∉ hex4 n := by
  simp [hex4, hexDigit_ne_cr]

theorem jsonEscapeChar_no_cr (c : Char) :
    ('\r' : Char) ∉ jsonEscapeChar c := by
  by_cases h0 : c = '"' <;> by_cases h1 : c = '\\' <;>
    by_cases h2 : c = '\n' <;> by_cases h3 : c = '\r' <;>
    by_cases h4 : c = '\t' <;> by_cases h5 : c.toNat = 0x08 <;>
    by_cases h6 : c.toNat = 0x0C <;> by_cases h7 : c.toNat < 0x20 <;>
    by_cases h8 : c.toNat = 0x2028 <;> by_cases h9 : c.toNat = 0x2029 <;>
    by_cases h10 : c = '<' <;> by_cases h11 : c = '>' <;>
    by_cases h12 : c = '&' <;>
    simp_all [jsonEscapeChar, hex4_ne_cr, eq_comm]

theorem json_escape_never_emits_cr (s : String) :
    ('\r' : Char) ∉ (jsonEscape s).data := by
  intro hmem
  change ('\r' : Char) ∈ flatMapChars jsonEscapeChar s.data at hmem
  exact flatMapChars_not_mem jsonEscapeChar '\r'
    (fun c hc => jsonEscapeChar_no_cr c hc) s.data hmem

/-- A single interpolation atom must open with `${`, matching RBL
`lex_line`'s emission of one `meta.interpolation.redblue` token. -/
theorem isInterpolationAtom_requires_marker (s : String)
    (h : isInterpolationAtom s = true) :
    ∃ after, s.data = '$' :: '{' :: after := by
  unfold isInterpolationAtom at h
  by_cases hv : isValidText s = true
  · simp only [hv, Bool.true_and] at h
    cases hd : s.data with
    | nil => simp [hd] at h
    | cons c cs =>
        by_cases hc : c = '$'
        · subst hc
          cases cs with
          | nil => simp [hd] at h
          | cons d ds =>
              by_cases hd' : d = '{'
              · subst hd'
                simp [hd]
              · simp [hd, hd'] at h
        · simp [hd, hc] at h
  · simp [hv] at h

/-- Differential single-atom classification examples mirroring
`tests/textmate_test.rbl` and `theorems/textmate.rbl`. `native_decide`
evaluates the executable definitions at compile time. -/
theorem classifyToken_comment_single_atom :
    classifyToken "// 你好" = TokenKind.comment := by
  native_decide

theorem classifyToken_comment_with_newline_invalid :
    classifyToken "// note\nx" = TokenKind.invalid := by
  native_decide

theorem classifyToken_whitespace_source :
    classifyToken " \u00a0" = TokenKind.source := by
  native_decide

theorem classifyToken_compound_expr_invalid :
    classifyToken "x = 1" = TokenKind.invalid := by
  native_decide

theorem classifyToken_string_with_interpolation_invalid :
    classifyToken "\"hi ${name}\"" = TokenKind.invalid := by
  native_decide

theorem classifyToken_interpolation_atom :
    classifyToken "${a + b}" = TokenKind.interpolation := by
  native_decide

theorem classifyToken_control_identifier_invalid :
    classifyToken "\u009fx" = TokenKind.invalid := by
  native_decide

end TextMate
