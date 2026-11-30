// ---------------------------------------------------------------------------
// jsonsv_enc.sv : JSON serializer
//
// Serializes a DOM back into JSON text.
//   json_enc::encode(node)        compact form (no whitespace)
//   json_enc::encode_pretty(node) indented form (2 spaces per level)
//
// Numbers are emitted from their preserved source text, so a parse/encode
// round-trip is exact even for values outside longint/double range.
// ---------------------------------------------------------------------------

class json_enc;

  // -- string escaping -------------------------------------------------------
  static function string esc(string s);
    string r = "\"";
    for (int i = 0; i < s.len(); i++) begin
      int c = s.getc(i) & 8'hFF;
      case (c)
        8'hFF:   r = {r, "\\u0000"};   // NUL marker (see CH_NULMARK)
        8'h22:   r = {r, "\\\""};
        8'h5C:   r = {r, "\\\\"};
        8'h08:   r = {r, "\\b"};
        8'h09:   r = {r, "\\t"};
        8'h0A:   r = {r, "\\n"};
        8'h0C:   r = {r, "\\f"};
        8'h0D:   r = {r, "\\r"};
        default:
          if (c < 8'h20) r = {r, $sformatf("\\u%04x", c)};
          else           r = {r, ch(c)};
      endcase
    end
    return {r, "\""};
  endfunction

  // -- node dispatch (compact) ------------------------------------------------
  static function string enc(json_node n);
    if (n == null) return "null";
    case (n.ntype)
      JSON_OBJECT: begin
        json_object o;
        string r = "{";
        bit first = 1;
        if (!$cast(o, n)) return "null";
        foreach (o.keys[i]) begin
          if (!first) r = {r, ","};
          first = 0;
          r = {r, esc(o.keys[i]), ":", enc(o.members[o.keys[i]])};
        end
        return {r, "}"};
      end
      JSON_ARRAY: begin
        json_array a;
        string r = "[";
        if (!$cast(a, n)) return "null";
        foreach (a.items[i]) begin
          if (i > 0) r = {r, ","};
          r = {r, enc(a.items[i])};
        end
        return {r, "]"};
      end
      default: begin
        json_value v;
        if (!$cast(v, n)) return "null";
        case (v.ntype)
          JSON_STRING: return esc(v.sval);
          JSON_NUMBER: return v.raw;
          JSON_BOOL:   return v.bval ? "true" : "false";
          JSON_NULL:   return "null";
          default:     return "null";
        endcase
      end
    endcase
  endfunction

  static function string encode(json_node n);
    return enc(n);
  endfunction

  // -- node dispatch (pretty) -------------------------------------------------
  static function string pad(int n);
    string p = "";
    repeat (n) p = {p, "  "};
    return p;
  endfunction

  static function string enc_pretty(json_node n, int indent);
    if (n == null) return "null";
    case (n.ntype)
      JSON_OBJECT: begin
        json_object o;
        string r = "{";
        if (!$cast(o, n)) return "null";
        if (o.size() == 0) return "{}";
        foreach (o.keys[i]) begin
          if (i > 0) r = {r, ","};
          r = {r, "\n", pad(indent + 1), esc(o.keys[i]), ": ",
               enc_pretty(o.members[o.keys[i]], indent + 1)};
        end
        return {r, "\n", pad(indent), "}"};
      end
      JSON_ARRAY: begin
        json_array a;
        string r = "[";
        if (!$cast(a, n)) return "null";
        if (a.size() == 0) return "[]";
        foreach (a.items[i]) begin
          if (i > 0) r = {r, ","};
          r = {r, "\n", pad(indent + 1), enc_pretty(a.items[i], indent + 1)};
        end
        return {r, "\n", pad(indent), "]"};
      end
      default:
        return enc(n);
    endcase
  endfunction

  static function string encode_pretty(json_node n);
    return enc_pretty(n, 0);
  endfunction

endclass

// ---------------------------------------------------------------------------
// node-level serialization
//
// Declared extern in json_node (jsonsv_dom.sv) and defined here because the
// bodies need json_enc, which is only declared in this file.
// ---------------------------------------------------------------------------
function string json_node::to_json();
  return json_enc::encode(this);
endfunction

function string json_node::to_json_pretty();
  return json_enc::encode_pretty(this);
endfunction

function void json_node::dump();
  $display("---- JSON node (%s) ----", type_name());
  $display("%s", json_enc::encode_pretty(this));
  $display("-----------------------");
endfunction
