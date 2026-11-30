// ---------------------------------------------------------------------------
// jsonsv_dom.sv : DOM node classes (value / array / object)
//
// Every node is also a read/write root. json_node carries the dotted-path
// walker (lookup), the typed accessors (get_string / get_longint / ...), the
// scalar extractors (as_string / ...) and the builder writes (set_* /
// append_* / remove), all resolved relative to the node itself. Containers
// only implement the one-segment hook child() plus their raw accessors, so a
// subtree handle is as convenient as the document:
//
//   json_object srv = doc.get_object("server");
//   longint port = srv.get_longint("port", 8080);      // server.port
//   void'(srv.set_string("host", "localhost"));        // server.host
//
// Writes report through doc.errors / doc.ok: each node holds a json_err handle
// to the owning document (see attach()), so a failure below a subtree handle
// lands in the same error queue as a document-level write.
//
// put_at(), mk_container() and the typed writers are DEFINED out of block at
// the end of this file: their bodies construct json_value / json_array /
// json_object, which are not complete yet inside json_node. The same applies
// to to_json/to_json_pretty/dump, defined in jsonsv_enc.sv.
// ---------------------------------------------------------------------------

typedef class json_value;
typedef class json_array;
typedef class json_object;

class json_node;
  json_type_e ntype;
  json_err    err;      // error sink of the owning document (null when detached)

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

  // -------------------------------------------------------------------------
  // navigation : one segment at a time, resolved by the concrete class
  // -------------------------------------------------------------------------
  // An object resolves a member key, an array a decimal index; scalars have
  // no children. This is the only hook the dotted-path walker needs.
  virtual function json_node child(string seg);
    return null;
  endfunction

  // number of children (0 for scalars)
  virtual function int size();
    return 0;
  endfunction

  // raw dotted-path lookup, relative to this node; numeric segments index
  // into arrays ("servers.alpha.ip", "products.0.name"). An empty path is the
  // node itself.
  function json_node lookup(string path);
    string    parts[$];
    json_node cur = this;
    if (path == "") return cur;
    split_key_path(path, parts);
    foreach (parts[i]) begin
      if (cur == null) return null;
      cur = cur.child(parts[i]);
    end
    return cur;
  endfunction

  // lookup plus a recorded error when the path is missing
  function json_node at(string path = "");
    json_node n = lookup(path);
    if (n == null)
      void'(fail($sformatf(
          "at('%s'): path does not exist (create it with set_object/set_array)",
          path)));
    return n;
  endfunction

  function bit exists(string path);
    return lookup(path) != null;
  endfunction

  // -------------------------------------------------------------------------
  // scalar extraction; json_value overrides these, other nodes keep defaults
  // -------------------------------------------------------------------------
  virtual function string as_string(string dflt = "");
    return dflt;
  endfunction

  virtual function longint as_longint(longint dflt = 0);
    return dflt;
  endfunction

  virtual function real as_real(real dflt = 0.0);
    return dflt;
  endfunction

  virtual function bit as_bool(bit dflt = 0);
    return dflt;
  endfunction

  // -------------------------------------------------------------------------
  // typed path accessors : relative to this node. A missing key or a type
  // mismatch yields the default (json_doc delegates here with this = root).
  // -------------------------------------------------------------------------
  function string get_string(string path, string dflt = "");
    json_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_string(dflt);
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    json_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_longint(dflt);
  endfunction

  function int get_int(string path, int dflt = 0);
    return int'(get_longint(path, longint'(dflt)));
  endfunction

  function real get_real(string path, real dflt = 0.0);
    json_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_real(dflt);
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    json_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_bool(dflt);
  endfunction

  function bit is_null(string path);
    json_node n = lookup(path);
    return (n != null && n.ntype == JSON_NULL);
  endfunction

  function json_array get_array(string path);
    json_node  n = lookup(path);
    json_array a;
    if (n != null && n.ntype == JSON_ARRAY) begin
      $cast(a, n);
      return a;
    end
    return null;
  endfunction

  function json_object get_object(string path);
    json_node   n = lookup(path);
    json_object o;
    if (n != null && n.ntype == JSON_OBJECT) begin
      $cast(o, n);
      return o;
    end
    return null;
  endfunction

  // -------------------------------------------------------------------------
  // error plumbing
  // -------------------------------------------------------------------------
  // record a builder failure through the owning sink; returns 0 so callers
  // can `return fail(...)`. A detached node (err == null) cannot report.
  function bit fail(string msg);
    if (err != null) return err.record_error(msg);
    return 0;
  endfunction

  // give this node (and, for containers, everything below it) the document's
  // error sink. Called when a subtree is installed in, or parsed into, a
  // document.
  virtual function void attach(json_err e);
    err = e;
  endfunction

  // -------------------------------------------------------------------------
  // writes : relative to this node, with the builder's path rules
  // -------------------------------------------------------------------------
  function bit set_node(string path, json_node n);
    if (n == null)
      return fail($sformatf(
          "set_node('%s'): value is null (use set_null() for JSON null)", path));
    if (path == "")
      return fail(
          "set_node(''): a node cannot replace itself; use a key/index path to write below the anchor node");
    return set_at(path, n);
  endfunction

  function bit set_at(string path, json_node n);
    string parts[$];
    split_key_path(path, parts);
    if (!path_ok(parts, path)) return 0;
    return put_at(parts, 0, n, path);
  endfunction

  // reject empty segments (from a leading/trailing/doubled '.') and paths that
  // are deeper than the parser's nesting limit
  function bit path_ok(string parts[$], string path);
    if (parts.size() > 1000)
      return fail($sformatf(
          "path '%s': %0d segments exceed the 1000-level nesting limit",
          path, parts.size()));
    foreach (parts[i])
      if (parts[i] == "")
        return fail($sformatf(
            "path '%s': empty segment (leading, trailing or doubled '.')", path));
    return 1;
  endfunction

  extern function json_node mk_container(string next_seg);
  extern function bit put_at(string parts[$], int i, json_node val, string path);

  extern function bit set_null(string path);
  extern function bit set_bool(string path, bit v);
  extern function bit set_string(string path, string v);
  extern function bit set_longint(string path, longint v);
  extern function bit set_int(string path, int v);
  extern function bit set_real(string path, real v);
  extern function bit set_object(string path);
  extern function bit set_array(string path);

  extern function bit append(string path, json_node n);
  extern function bit append_null(string path);
  extern function bit append_bool(string path, bit v);
  extern function bit append_string(string path, string v);
  extern function bit append_longint(string path, longint v);
  extern function bit append_int(string path, int v);
  extern function bit append_real(string path, real v);
  extern function bit append_object(string path);
  extern function bit append_array(string path);

  extern function bit remove(string path);

  // serialization of this subtree only
  extern function string to_json();
  extern function string to_json_pretty();
  extern function void   dump();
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

  virtual function string as_string(string dflt = "");
    if (ntype == JSON_STRING) return sval;
    return dflt;
  endfunction

  virtual function longint as_longint(longint dflt = 0);
    if (ntype == JSON_NUMBER && is_int) return ival;
    return dflt;
  endfunction

  virtual function real as_real(real dflt = 0.0);
    if (ntype == JSON_NUMBER) return fval;
    return dflt;
  endfunction

  virtual function bit as_bool(bit dflt = 0);
    if (ntype == JSON_BOOL) return bval;
    return dflt;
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
    if (n != null && err != null && n.err != err) n.attach(err);
  endfunction

  virtual function int size();
    return items.size();
  endfunction

  function json_node get(int idx);
    if (idx < 0 || idx >= items.size()) return null;
    return items[idx];
  endfunction

  // a decimal segment is an element index
  virtual function json_node child(string seg);
    longint idx = seg_index(seg);
    if (idx < 0) return null;
    return get(int'(idx));
  endfunction

  // Largest index the builder accepts, so a typo in a path cannot allocate
  // an unbounded array of nulls.
  localparam int MAX_INDEX = 100000;

  // Store `n` at `idx`, padding any gap with JSON nulls. Returns 0 when the
  // index is negative or beyond MAX_INDEX.
  function bit set(int idx, json_node n);
    if (idx < 0 || idx > MAX_INDEX) return 0;
    while (items.size() <= idx) begin
      json_value pad = json_value::mk_null();
      if (err != null) pad.attach(err);
      items.push_back(pad);
    end
    items[idx] = n;
    if (n != null && err != null && n.err != err) n.attach(err);
    return 1;
  endfunction

  // Remove the element at `idx` (later elements shift down).
  function bit del(int idx);
    if (idx < 0 || idx >= items.size()) return 0;
    items.delete(idx);
    return 1;
  endfunction

  virtual function void attach(json_err e);
    super.attach(e);
    foreach (items[i])
      if (items[i] != null && items[i].err != e) items[i].attach(e);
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
    if (n != null && err != null && n.err != err) n.attach(err);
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

  // a member key is a direct child
  virtual function json_node child(string seg);
    return get(seg);
  endfunction

  virtual function void attach(json_err e);
    super.attach(e);
    foreach (members[k])
      if (members[k] != null && members[k].err != e) members[k].attach(e);
  endfunction

  virtual function string to_string();
    return $sformatf("<object size=%0d>", members.num());
  endfunction
endclass

// ===========================================================================
// json_node write API -- out of block, below the concrete classes
// ===========================================================================

// container to create for an intermediate path segment
function json_node json_node::mk_container(string next_seg);
  json_array  a;
  json_object o;
  if (wants_array(next_seg)) begin
    a = new();
    return a;
  end
  o = new();
  return o;
endfunction

// recursive descent: writes `val` under parts[i..], creating intermediate
// containers. `this` is the current container and is never replaced (existing
// containers are mutated in place, so no parent pointer is needed).
function bit json_node::put_at(string parts[$], int i, json_node val,
                               string path);
  string seg  = parts[i];
  bit    last = (i == parts.size() - 1);

  if (ntype == JSON_OBJECT) begin
    json_object o;
    json_node   kid;
    $cast(o, this);
    if (last) begin
      o.put(seg, val);
      return 1;
    end
    kid = o.get(seg);
    if (kid == null) begin
      kid = mk_container(parts[i + 1]);
      o.put(seg, kid);
    end
    return kid.put_at(parts, i + 1, val, path);
  end

  if (ntype == JSON_ARRAY) begin
    json_array a;
    json_node  kid;
    longint    idx;
    $cast(a, this);
    if (last && seg == "-") begin
      a.add(val);
      return 1;
    end
    idx = seg_index(seg);
    if (idx < 0)
      return fail($sformatf(
          "path '%s': array segment '%s' is not a non-negative index or '-'",
          path, seg));
    if (last)
      return a.set(int'(idx), val) ? 1
           : fail($sformatf(
               "path '%s': array index %0d out of range (max %0d)",
               path, idx, json_array::MAX_INDEX));
    kid = a.get(int'(idx));
    if (kid == null) begin
      kid = mk_container(parts[i + 1]);
      if (!a.set(int'(idx), kid))
        return fail($sformatf(
            "path '%s': array index %0d out of range (max %0d)",
            path, idx, json_array::MAX_INDEX));
    end
    return kid.put_at(parts, i + 1, val, path);
  end

  if (i == 0)
    return fail($sformatf(
        "path '%s': the anchor node is a %s scalar; cannot hold members",
        path, type_name()));
  return fail($sformatf(
      "path '%s': segment '%s' is a %s scalar; %s",
      path, parts[i - 1], type_name(),
      "cannot hold members (replace it with set_object/set_array first)"));
endfunction

function bit json_node::set_null(string path);
  return set_node(path, json_value::mk_null());
endfunction

function bit json_node::set_bool(string path, bit v);
  return set_node(path, json_value::mk_bool(v));
endfunction

function bit json_node::set_string(string path, string v);
  return set_node(path, json_value::mk_string(v));
endfunction

function bit json_node::set_longint(string path, longint v);
  return set_node(path, json_value::mk_int(v));
endfunction

function bit json_node::set_int(string path, int v);
  return set_longint(path, longint'(v));
endfunction

function bit json_node::set_real(string path, real v);
  if (!real_is_finite(v))
    return fail($sformatf(
        "set_real('%s'): %g is not representable in JSON (no NaN/Infinity)",
        path, v));
  return set_node(path, json_value::mk_real(v));
endfunction

function bit json_node::set_object(string path);
  json_object o = new();
  return set_node(path, o);
endfunction

function bit json_node::set_array(string path);
  json_array a = new();
  return set_node(path, a);
endfunction

// Append a node to the array at `path` (created when missing). With an empty
// path the node itself must be an array.
function bit json_node::append(string path, json_node n);
  json_array a;
  if (path == "") begin
    if (!$cast(a, this))
      return fail(
          "append(''): the anchor node is not an array; give a path or use set_*()");
    if (n == null)
      return fail("append(''): value is null (use append_null())");
    a.add(n);
    return 1;
  end
  return set_at({path, ".-"}, n);
endfunction

function bit json_node::append_null(string path);
  return append(path, json_value::mk_null());
endfunction

function bit json_node::append_bool(string path, bit v);
  return append(path, json_value::mk_bool(v));
endfunction

function bit json_node::append_string(string path, string v);
  return append(path, json_value::mk_string(v));
endfunction

function bit json_node::append_longint(string path, longint v);
  return append(path, json_value::mk_int(v));
endfunction

function bit json_node::append_int(string path, int v);
  return append_longint(path, longint'(v));
endfunction

function bit json_node::append_real(string path, real v);
  if (!real_is_finite(v))
    return fail($sformatf(
        "append_real('%s'): %g is not representable in JSON", path, v));
  return append(path, json_value::mk_real(v));
endfunction

function bit json_node::append_object(string path);
  json_object o = new();
  return append(path, o);
endfunction

function bit json_node::append_array(string path);
  json_array a = new();
  return append(path, a);
endfunction

// Remove the member `path` addresses (object key or array element).
function bit json_node::remove(string path);
  string    parts[$];
  string    seg;
  json_node parent;
  if (path == "")
    return fail(
        "remove(''): cannot remove the anchor node; remove it from its parent");
  split_key_path(path, parts);
  if (!path_ok(parts, path)) return 0;
  seg    = parts[parts.size() - 1];
  parent = this;
  if (parts.size() > 1) parent = lookup(join_key_path(parts, parts.size() - 1));
  if (parent == null)
    return fail($sformatf("remove('%s'): path does not exist", path));

  if (parent.ntype == JSON_OBJECT) begin
    json_object o;
    $cast(o, parent);
    if (!o.del(seg))
      return fail($sformatf("remove('%s'): no such key '%s'", path, seg));
    return 1;
  end

  if (parent.ntype == JSON_ARRAY) begin
    json_array a;
    longint    idx;
    $cast(a, parent);
    idx = seg_index(seg);
    if (idx < 0)
      return fail($sformatf(
          "remove('%s'): array segment '%s' is not a non-negative index",
          path, seg));
    if (!a.del(int'(idx)))
      return fail($sformatf(
          "remove('%s'): index %0d out of range (size %0d)",
          path, idx, a.size()));
    return 1;
  end

  return fail($sformatf(
      "remove('%s'): parent is a %s, not a container", path, parent.type_name()));
endfunction
