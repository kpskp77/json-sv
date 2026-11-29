// ---------------------------------------------------------------------------
// jsonsv_parser.sv : recursive-descent JSON parser (RFC 8259)
//
// Produces a DOM rooted at `root` (any JSON value, not just an object).
// Errors are collected in `errors` (with line/col); parsing stops at the
// first structural error but never aborts the simulation.
//
// Strict RFC 8259 grammar:
//   - top level may be any value (object, array, string, number, ...)
//   - no comments, no trailing commas, no single quotes
//   - numbers: -?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?
//   - strings: only \" \\ \/ \b \f \n \r \t \uXXXX escapes; raw control
//     characters (< 0x20) are rejected; \u surrogate pairs are combined and
//     unpaired surrogates are rejected
//   - the document must be valid UTF-8 (checked before parsing)
//
// Implementation limits / choices:
//   - nesting deeper than `max_depth` is rejected (protects the simulator
//     stack from inputs like 100000 nested arrays)
//   - duplicate object keys keep the LAST value
//   - numbers keep their source text, so huge integers / exponents
//     round-trip exactly even when they exceed longint / double range
// ---------------------------------------------------------------------------

class json_parser;
  json_lexer lex;
  json_node  root;
  string     errors[$];
  int        max_depth;

  function new(string text, int max_depth = 1000);
    lex           = new(text);
    root          = null;
    this.max_depth = max_depth;
  endfunction

  function bit ok();
    return errors.size() == 0;
  endfunction

  function void err(string msg);
    errors.push_back($sformatf("line %0d, col %0d: %s",
                               lex.line, lex.col, msg));
  endfunction

  // -------------------------------------------------------------------------
  // top level
  // -------------------------------------------------------------------------
  function void parse();
    lex.skip_ws();
    if (lex.at_eof()) begin
      err("empty document");
      return;
    end
    root = parse_value(0);
    if (root == null) return;
    lex.skip_ws();
    if (!lex.at_eof())
      err($sformatf("trailing character '%c' after JSON value", lex.peek()));
  endfunction

  function bit expect_ch(int c);
    if (lex.peek() == c) begin
      void'(lex.get());
      return 1;
    end
    if (lex.at_eof()) err($sformatf("expected '%c', found end of input", c));
    else err($sformatf("expected '%c', found '%c'", c, lex.peek()));
    return 0;
  endfunction

  // -------------------------------------------------------------------------
  // values
  // -------------------------------------------------------------------------
  function json_node parse_value(int depth);
    int c;
    if (depth > max_depth) begin
      err($sformatf("nesting deeper than %0d levels", max_depth));
      return null;
    end
    lex.skip_ws();
    c = lex.peek();
    case (c)
      CH_QUOTE:  return json_value::mk_string(parse_string());
      CH_LBRACE: return parse_object(depth);
      CH_LBRK:   return parse_array(depth);
      "t":       return parse_literal("true",  json_value::mk_bool(1));
      "f":       return parse_literal("false", json_value::mk_bool(0));
      "n":       return parse_literal("null",  json_value::mk_null());
      default: begin
        if (c == CH_MINUS || is_digit(c)) return parse_number();
        if (c == -1) err("unexpected end of input, expected a value");
        else err($sformatf("unexpected character '%c', expected a value", c));
        return null;
      end
    endcase
  endfunction

  // exact keyword match ("true"/"false"/"null")
  function json_node parse_literal(string word, json_value v);
    for (int i = 0; i < word.len(); i++) begin
      if (lex.peek() != word.getc(i)) begin
        err($sformatf("invalid literal, expected '%s'", word));
        return null;
      end
      void'(lex.get());
    end
    return v;
  endfunction

  // -------------------------------------------------------------------------
  // numbers: -?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?
  // -------------------------------------------------------------------------
  function json_node parse_number();
    string tok = "";
    string digits;
    bit    is_int;
    real   f = 0.0;

    if (lex.peek() == CH_MINUS)
      tok = {tok, ch(lex.get())};

    // integer part
    if (lex.peek() == "0") begin
      tok = {tok, ch(lex.get())};
      if (is_digit(lex.peek())) begin
        err("leading zeros are not allowed in numbers");
        return null;
      end
    end else if (is_digit(lex.peek())) begin
      while (is_digit(lex.peek()))
        tok = {tok, ch(lex.get())};
    end else begin
      err("expected digit in number");
      return null;
    end

    // fraction
    if (lex.peek() == CH_DOT) begin
      tok = {tok, ch(lex.get())};
      if (!is_digit(lex.peek())) begin
        err("expected digit after decimal point");
        return null;
      end
      while (is_digit(lex.peek()))
        tok = {tok, ch(lex.get())};
    end

    // exponent
    if (lex.peek() == "e" || lex.peek() == "E") begin
      tok = {tok, ch(lex.get())};
      if (lex.peek() == CH_PLUS || lex.peek() == CH_MINUS)
        tok = {tok, ch(lex.get())};
      if (!is_digit(lex.peek())) begin
        err("expected digit in exponent");
        return null;
      end
      while (is_digit(lex.peek()))
        tok = {tok, ch(lex.get())};
    end

    is_int = !has_float_char(tok);
    if (is_int) begin
      longint v = 0;
      bit fits;
      fits = int_fits_longint(tok);
      if (fits) void'($sscanf(tok, "%d", v));
      void'($sscanf(tok, "%f", f));
      return json_value::mk_number(tok, v, fits, f);
    end
    void'($sscanf(tok, "%f", f));
    return json_value::mk_number(tok, 0, 0, f);
  endfunction

  function bit has_float_char(string tok);
    for (int i = 0; i < tok.len(); i++) begin
      int c = tok.getc(i);
      if (c == CH_DOT || c == "e" || c == "E") return 1;
    end
    return 0;
  endfunction

  // does the decimal integer text fit into a signed 64-bit longint?
  function bit int_fits_longint(string tok);
    string digits = tok;
    string limit;
    if (digits.len() > 0 && digits.getc(0) == CH_MINUS) begin
      digits = digits.substr(1, digits.len() - 1);
      limit  = "9223372036854775808";   // |min|
    end else begin
      limit = "9223372036854775807";    // max
    end
    if (digits.len() != limit.len()) return digits.len() < limit.len();
    return digits <= limit;   // same length: lexicographic compare works
  endfunction

  // -------------------------------------------------------------------------
  // strings
  // -------------------------------------------------------------------------
  function string parse_string();
    string s = "";
    void'(lex.get());                        // opening "
    forever begin
      int c = lex.get();
      if (c == -1) begin
        err("unterminated string");
        break;
      end
      if (c == CH_QUOTE) break;
      if (c == CH_BSLASH) begin
        string esc = parse_escape();
        if (errors.size() > 0) break;
        s = {s, esc};
      end else if (c < 8'h20) begin
        err($sformatf("unescaped control character 0x%02x in string", c));
        break;
      end else begin
        s = {s, ch(c)};
      end
    end
    return s;
  endfunction

  // parse one escape sequence after a consumed backslash
  function string parse_escape();
    int c = lex.get();
    case (c)
      "\"":  return ch(CH_QUOTE);
      "\\":  return ch(CH_BSLASH);
      "/":   return ch(CH_SLASH);
      "b":   return ch(8);
      "f":   return ch(12);
      "n":   return ch(10);
      "r":   return ch(13);
      "t":   return ch(9);
      "u":   return parse_unicode_escape();
      default: begin
        if (c == -1) err("unterminated string escape");
        else err($sformatf("invalid escape sequence '\\%c'", c));
        return "";
      end
    endcase
  endfunction

  // \uXXXX, combining UTF-16 surrogate pairs into one code point
  function string parse_unicode_escape();
    int cp = read_hex4();
    if (errors.size() > 0) return "";
    if (cp >= 32'hD800 && cp <= 32'hDBFF) begin
      // high surrogate: a low surrogate must follow
      int lo;
      if (lex.peek() != CH_BSLASH || lex.peek(1) != "u") begin
        err("unpaired UTF-16 surrogate in \\u escape");
        return "";
      end
      void'(lex.get()); void'(lex.get());   // "\u"
      lo = read_hex4();
      if (errors.size() > 0) return "";
      if (lo < 32'hDC00 || lo > 32'hDFFF) begin
        err("unpaired UTF-16 surrogate in \\u escape");
        return "";
      end
      cp = 32'h10000 + ((cp - 32'hD800) << 10) + (lo - 32'hDC00);
    end else if (cp >= 32'hDC00 && cp <= 32'hDFFF) begin
      err("unpaired UTF-16 surrogate in \\u escape");
      return "";
    end
    return utf8_enc(cp);
  endfunction

  function int read_hex4();
    int cp = 0;
    for (int i = 0; i < 4; i++) begin
      int d = lex.get();
      if (!is_hex_digit(d)) begin
        err("invalid \\u escape (expected 4 hex digits)");
        return 0;
      end
      cp = (cp << 4) | hex_val(d);
    end
    return cp;
  endfunction

  // -------------------------------------------------------------------------
  // arrays
  // -------------------------------------------------------------------------
  function json_array parse_array(int depth);
    json_array a = new();
    void'(lex.get());                        // '['
    lex.skip_ws();
    if (lex.peek() == CH_RBRK) begin
      void'(lex.get());
      return a;
    end
    forever begin
      json_node v = parse_value(depth + 1);
      if (v == null) return a;               // error already recorded
      a.add(v);
      lex.skip_ws();
      if (lex.peek() == CH_COMMA) begin
        void'(lex.get());
        continue;
      end
      if (lex.peek() == CH_RBRK) begin
        void'(lex.get());
        return a;
      end
      if (lex.at_eof()) err("unterminated array");
      else err($sformatf("expected ',' or ']' in array, found '%c'",
                         lex.peek()));
      return a;
    end
    return a;
  endfunction

  // -------------------------------------------------------------------------
  // objects
  // -------------------------------------------------------------------------
  function json_object parse_object(int depth);
    json_object o = new();
    void'(lex.get());                        // '{'
    lex.skip_ws();
    if (lex.peek() == CH_RBRACE) begin
      void'(lex.get());
      return o;
    end
    forever begin
      string key;
      json_node v;
      lex.skip_ws();
      if (lex.peek() != CH_QUOTE) begin
        if (lex.at_eof()) err("unterminated object");
        else err($sformatf("expected string key in object, found '%c'",
                           lex.peek()));
        return o;
      end
      key = parse_string();
      if (errors.size() > 0) return o;
      lex.skip_ws();
      if (!expect_ch(CH_COLON)) return o;
      v = parse_value(depth + 1);
      if (v == null) return o;               // error already recorded
      o.put(key, v);                         // duplicate key: last wins
      lex.skip_ws();
      if (lex.peek() == CH_COMMA) begin
        void'(lex.get());
        continue;
      end
      if (lex.peek() == CH_RBRACE) begin
        void'(lex.get());
        return o;
      end
      if (lex.at_eof()) err("unterminated object");
      else err($sformatf("expected ',' or '}' in object, found '%c'",
                         lex.peek()));
      return o;
    end
    return o;
  endfunction
endclass
