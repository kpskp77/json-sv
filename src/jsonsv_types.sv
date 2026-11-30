// ---------------------------------------------------------------------------
// jsonsv_types.sv : common types, character helpers, input validation
// ---------------------------------------------------------------------------

typedef enum {
  JSON_INVALID,
  JSON_NULL,
  JSON_BOOL,
  JSON_NUMBER,
  JSON_STRING,
  JSON_ARRAY,
  JSON_OBJECT
} json_type_e;

// character constants (avoid repeating string-literal comparisons)
localparam int CH_LF     = 10;
localparam int CH_CR     = 13;
localparam int CH_TAB    = 9;
localparam int CH_SP     = 32;
localparam int CH_QUOTE  = 34;  // "
localparam int CH_PLUS   = 43;  // +
localparam int CH_COMMA  = 44;  // ,
localparam int CH_MINUS  = 45;  // -
localparam int CH_DOT    = 46;  // .
localparam int CH_SLASH  = 47;  // /
localparam int CH_COLON  = 58;  // :
localparam int CH_LBRK   = 91;  // [
localparam int CH_RBRK   = 93;  // ]
localparam int CH_BSLASH = 92;  // backslash
localparam int CH_LBRACE = 123; // {
localparam int CH_RBRACE = 125; // }

// NUL workaround --------------------------------------------------------------
// VCS' $sformatf("%c", 0) yields a space, so an SV string cannot carry a NUL
// byte. Escaped  values are therefore stored as this marker byte. 0xFF
// never occurs in valid UTF-8, so the marker is unambiguous.
localparam int CH_NULMARK = 8'hFF;

// ---------------------------------------------------------------------------
// json_err : shared error sink
//
// Every node and the document report failures here. json_doc derives from it,
// so `doc.errors` / `doc.ok` / `doc.record_error()` are unchanged; a node holds
// a handle to the very same object (see json_node::attach), which is how a
// write below a subtree handle reaches the document that owns it.
// ---------------------------------------------------------------------------
class json_err;
  string errors[$];
  bit    ok = 0;

  // record a failure: message + ok=0, returns 0 for `return` chaining
  function bit record_error(string msg);
    errors.push_back(msg);
    ok = 0;
    return 0;
  endfunction

  // drop accrued messages; a plain sink is sound once its queue is empty
  virtual function void clear_errors();
    errors.delete();
    ok = 1;
  endfunction
endclass

// ---------------------------------------------------------------------------
// character classification helpers
// ---------------------------------------------------------------------------
function automatic bit is_digit(int c);
  return (c >= "0" && c <= "9");
endfunction

function automatic bit is_hex_digit(int c);
  return is_digit(c) || (c >= "a" && c <= "f") || (c >= "A" && c <= "F");
endfunction

// numeric value of a hex digit character
function automatic int hex_val(int c);
  if (c >= "0" && c <= "9") return c - "0";
  if (c >= "a" && c <= "f") return c - "a" + 10;
  if (c >= "A" && c <= "F") return c - "A" + 10;
  return -1;
endfunction

// JSON whitespace (RFC 8259): space, tab, LF, CR
function automatic bit is_json_ws(int c);
  return c == CH_SP || c == CH_TAB || c == CH_LF || c == CH_CR;
endfunction

// single byte -> string (safe wrapper around %c)
function automatic string ch(int c);
  return $sformatf("%c", c);
endfunction

// string -> longint (best effort)
function automatic longint to_int(string s);
  longint v = 0;
  void'($sscanf(s, "%d", v));
  return v;
endfunction

function automatic bit is_all_digits(string s);
  if (s.len() == 0) return 0;
  for (int i = 0; i < s.len(); i++)
    if (!is_digit(s.getc(i))) return 0;
  return 1;
endfunction

// ---------------------------------------------------------------------------
// dotted-path helpers (shared by the node API and the document builder)
// ---------------------------------------------------------------------------

// split a dotted path into its segments ("a.b.0" -> {"a", "b", "0"})
function automatic void split_key_path(string path, ref string parts[$]);
  string cur = "";
  parts.delete();
  for (int i = 0; i < path.len(); i++) begin
    if (path.getc(i) == CH_DOT) begin
      parts.push_back(cur);
      cur = "";
    end else begin
      cur = {cur, ch(path.getc(i))};
    end
  end
  parts.push_back(cur);
endfunction

// first `n` segments joined back into a dotted path
function automatic string join_key_path(string parts[$], int n);
  string s = "";
  for (int i = 0; i < n; i++) begin
    if (i > 0) s = {s, "."};
    s = {s, parts[i]};
  end
  return s;
endfunction

// index encoded in an array path segment; -1 when it is not a usable index
function automatic longint seg_index(string seg);
  if (!is_all_digits(seg)) return -1;
  if (seg.len() > 18) return -1;   // would overflow longint
  return to_int(seg);
endfunction

// a segment that addresses an array (all digits) or appends to one ("-")
function automatic bit wants_array(string seg);
  return (seg == "-") || is_all_digits(seg);
endfunction

// encode a unicode code point as UTF-8 bytes in a string
// NOTE: constants must be 32-bit; a 16-bit literal like 16'h10000 truncates
//       to 0 and silently breaks the branch selection.
function automatic string utf8_enc(int cp);
  if (cp == 0)                 // cannot store a NUL byte, use the marker
    return ch(CH_NULMARK);
  if (cp < 32'h80)
    return ch(cp);
  else if (cp < 32'h800)
    return {ch(32'hC0 | (cp >> 6)),
            ch(32'h80 | (cp & 32'h3F))};
  else if (cp < 32'h10000)
    return {ch(32'hE0 | (cp >> 12)),
            ch(32'h80 | ((cp >> 6) & 32'h3F)),
            ch(32'h80 | (cp & 32'h3F))};
  else
    return {ch(32'hF0 | (cp >> 18)),
            ch(32'h80 | ((cp >> 12) & 32'h3F)),
            ch(32'h80 | ((cp >> 6) & 32'h3F)),
            ch(32'h80 | (cp & 32'h3F))};
endfunction

// ---------------------------------------------------------------------------
// input validation: the document must be valid UTF-8 (RFC 8259 section 8.1);
// one UTF-8 BOM at the very start is tolerated (and skipped by the parser).
// Control characters are NOT checked here -- the grammar rejects them wherever
// they are not legal (whitespace, unescaped in strings, ...).
// ---------------------------------------------------------------------------

// line/column (1-based) of byte index `idx` inside a byte queue
function automatic string pos_of(int unsigned b[$], int idx);
  int line = 1, col = 1;
  for (int i = 0; i < idx && i < b.size(); i++)
    if (b[i] == CH_LF) begin
      line++;
      col = 1;
    end else
      col++;
  return $sformatf("line %0d, col %0d", line, col);
endfunction

// Strict UTF-8 check over raw bytes. Returns 1 when valid; otherwise 0 with
// `bad` set to the index of the offending byte.
function automatic bit utf8_scan(int unsigned b[$], ref int bad);
  int i = 0;
  int n = b.size();
  int c, c1, c2, c3;
  bad = -1;
  while (i < n) begin
    c = b[i];
    if (c < 8'h80) begin
      i++;
      continue;
    end
    if (c >= 8'hC2 && c <= 8'hDF) begin
      if (i + 2 > n) begin bad = i; return 0; end
      c1 = b[i + 1];
      if (c1 < 8'h80 || c1 > 8'hBF) begin bad = i; return 0; end
      i += 2;
    end
    else if (c == 8'hE0) begin
      if (i + 3 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2];
      if (c1 < 8'hA0 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF)
        begin bad = i; return 0; end
      i += 3;
    end
    else if ((c >= 8'hE1 && c <= 8'hEC) || c == 8'hEE || c == 8'hEF) begin
      if (i + 3 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2];
      if (c1 < 8'h80 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF)
        begin bad = i; return 0; end
      i += 3;
    end
    else if (c == 8'hED) begin            // exclude UTF-16 surrogates
      if (i + 3 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2];
      if (c1 < 8'h80 || c1 > 8'h9F || c2 < 8'h80 || c2 > 8'hBF)
        begin bad = i; return 0; end
      i += 3;
    end
    else if (c == 8'hF0) begin
      if (i + 4 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2]; c3 = b[i + 3];
      if (c1 < 8'h90 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF ||
          c3 < 8'h80 || c3 > 8'hBF) begin bad = i; return 0; end
      i += 4;
    end
    else if (c >= 8'hF1 && c <= 8'hF3) begin
      if (i + 4 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2]; c3 = b[i + 3];
      if (c1 < 8'h80 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF ||
          c3 < 8'h80 || c3 > 8'hBF) begin bad = i; return 0; end
      i += 4;
    end
    else if (c == 8'hF4) begin            // stop at U+10FFFF
      if (i + 4 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2]; c3 = b[i + 3];
      if (c1 < 8'h80 || c1 > 8'h8F || c2 < 8'h80 || c2 > 8'hBF ||
          c3 < 8'h80 || c3 > 8'hBF) begin bad = i; return 0; end
      i += 4;
    end
    else begin
      bad = i;                            // 0x80-0xC1, 0xF5-0xFF
      return 0;
    end
  end
  return 1;
endfunction

// Validate a raw document given as bytes. Returns "" when acceptable,
// otherwise a "line L, col C: msg" diagnostic.
// Works on bytes (not on a string) so that NUL bytes cannot get lost in
// string handling.
function automatic string validate_bytes(int unsigned b[$]);
  int n = b.size();
  int bad;

  for (int i = 0; i < n; i++) begin
    // a raw NUL byte is never legal JSON (must be escaped inside strings)
    if (b[i] == 0)
      return {pos_of(b, i), ": NUL byte is not allowed (escape it as )"};
  end

  if (!utf8_scan(b, bad))
    return {pos_of(b, bad), ": invalid UTF-8 encoding"};

  return "";
endfunction

// convenience wrapper for callers that already hold the document as a string
function automatic string validate_text(string s);
  int unsigned b[$];
  for (int i = 0; i < s.len(); i++) b.push_back(s.getc(i) & 8'hFF);
  return validate_bytes(b);
endfunction

// strip one leading UTF-8 BOM (EF BB BF), if present
function automatic string strip_bom(string s);
  if (s.len() >= 3 &&
      (s.getc(0) & 8'hFF) == 8'hEF &&
      (s.getc(1) & 8'hFF) == 8'hBB &&
      (s.getc(2) & 8'hFF) == 8'hBF)
    return s.substr(3, s.len() - 1);
  return s;
endfunction

// ---------------------------------------------------------------------------
// number text synthesis (used by the builder API)
//
// JSON has no NaN/Infinity, so real_is_finite() guards every real that is
// converted to JSON number text. fmt_real() emits the shortest decimal form
// that reparses to exactly the same double, so builder-produced documents
// stay readable (0.1 instead of 0.10000000000000001) without losing bits.
// ---------------------------------------------------------------------------
function automatic bit real_is_finite(real f);
  return (f == f) && (f < 1.7976931348623157e308) &&
         (f > -1.7976931348623157e308);
endfunction

function automatic string fmt_real(real f);
  string s;
  real   back;
  s = $sformatf("%.15g", f);
  if ($sscanf(s, "%f", back) == 1 && back == f) return s;
  s = $sformatf("%.16g", f);
  if ($sscanf(s, "%f", back) == 1 && back == f) return s;
  return $sformatf("%.17g", f);
endfunction
