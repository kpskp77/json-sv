// ---------------------------------------------------------------------------
// jsonsv_dom.sv : DOM node classes (value / array / object)
// ---------------------------------------------------------------------------

class json_node;
  json_type_e ntype;

  function new(json_type_e t = JSON_INVALID);
    ntype = t;
  endfunction

  virtual function string type_name();
    case (ntype)
      JSON_NULL:   return "null";
      JSON_BOOL:   return "boolean";
      JSON_NUMBER: return "number";
      JSON_STRING: return "string";
      JSON_ARRAY:  return "array";
      JSON_OBJECT: return "object";
      default:     return "invalid";
    endcase
  endfunction

  virtual function string to_string();
    return "<node>";
  endfunction
endclass

// ---------------------------------------------------------------------------
// scalar value (null / boolean / number / string)
//
// Numbers keep their original text in `raw` so serialization is exact and
// values outside longint/double range survive a parse/encode round-trip.
//   is_int : number has no fraction/exponent and fits into a longint
//   ival   : valid when is_int
//   fval   : best-effort double value (always filled for numbers)
// ---------------------------------------------------------------------------
class json_value extends json_node;
  string  sval;    // JSON_STRING
  bit     bval;    // JSON_BOOL
  string  raw;     // JSON_NUMBER: original token text
  longint ival;    // JSON_NUMBER: integer value (when is_int)
  real    fval;    // JSON_NUMBER: floating-point value (best effort)
  bit     is_int;  // JSON_NUMBER: ival is valid

  function new(json_type_e t);
    super.new(t);
  endfunction

  static function json_value mk_null();
    json_value v = new(JSON_NULL);
    return v;
  endfunction

  static function json_value mk_bool(bit b);
    json_value v = new(JSON_BOOL);
    v.bval = b;
    return v;
  endfunction

  static function json_value mk_int(longint i);
    json_value v = new(JSON_NUMBER);
    v.ival   = i;
    v.fval   = i;
    v.is_int = 1;
    v.raw    = $sformatf("%0d", i);
    return v;
  endfunction

  // Shortest text that reparses to the same double (see fmt_real); callers
  // that need a JSON-valid value must reject NaN/inf before calling this.
  static function json_value mk_real(real f);
    json_value v = new(JSON_NUMBER);
    v.fval   = f;
    v.is_int = 0;
    v.raw    = fmt_real(f);
    return v;
  endfunction

  // number parsed from source text (raw is kept verbatim)
  static function json_value mk_number(string raw, longint ival, bit is_int,
                                       real fval);
    json_value v = new(JSON_NUMBER);
    v.raw    = raw;
    v.ival   = ival;
    v.is_int = is_int;
    v.fval   = fval;
    return v;
  endfunction

  static function json_value mk_string(string s);
    json_value v = new(JSON_STRING);
    v.sval = s;
    return v;
  endfunction

  virtual function string to_string();
    case (ntype)
      JSON_NULL:   return "null";
      JSON_BOOL:   return bval ? "true" : "false";
      JSON_NUMBER: return raw;
      JSON_STRING: return $sformatf("\"%s\"", sval);
      default:     return "<value>";
    endcase
  endfunction
endclass

// ---------------------------------------------------------------------------
// array
// ---------------------------------------------------------------------------
class json_array extends json_node;
  json_node items[$];

  function new();
    super.new(JSON_ARRAY);
  endfunction

  function void add(json_node n);
    items.push_back(n);
  endfunction

  function int size();
    return items.size();
  endfunction

  function json_node get(int idx);
    if (idx < 0 || idx >= items.size()) return null;
    return items[idx];
  endfunction

  // Largest index the builder accepts, so a typo in a path cannot allocate
  // an unbounded array of nulls.
  localparam int MAX_INDEX = 100000;

  // Store `n` at `idx`, padding any gap with JSON nulls. Returns 0 when the
  // index is negative or beyond MAX_INDEX.
  function bit set(int idx, json_node n);
    if (idx < 0 || idx > MAX_INDEX) return 0;
    while (items.size() <= idx) items.push_back(json_value::mk_null());
    items[idx] = n;
    return 1;
  endfunction

  // Remove the element at `idx` (later elements shift down).
  function bit del(int idx);
    if (idx < 0 || idx >= items.size()) return 0;
    items.delete(idx);
    return 1;
  endfunction

  virtual function string to_string();
    return $sformatf("<array size=%0d>", items.size());
  endfunction
endclass

// ---------------------------------------------------------------------------
// object
//
// `members` gives O(1) lookup; `keys` preserves document order for
// serialization and dumping. Duplicate keys in the source keep the LAST
// value (like most JSON implementations).
// ---------------------------------------------------------------------------
class json_object extends json_node;
  json_node members[string];
  string    keys[$];

  function new();
    super.new(JSON_OBJECT);
  endfunction

  function bit exists(string k);
    return members.exists(k);
  endfunction

  function json_node get(string k);
    if (members.exists(k)) return members[k];
    return null;
  endfunction

  function void put(string k, json_node n);
    if (!members.exists(k)) keys.push_back(k);
    members[k] = n;
  endfunction

  // Remove key `k`; returns 0 when the key is not present.
  function bit del(string k);
    if (!members.exists(k)) return 0;
    members.delete(k);
    foreach (keys[i])
      if (keys[i] == k) begin
        keys.delete(i);
        break;
      end
    return 1;
  endfunction

  function int size();
    return members.num();
  endfunction

  virtual function string to_string();
    return $sformatf("<object size=%0d>", members.num());
  endfunction
endclass
