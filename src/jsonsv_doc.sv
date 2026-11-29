// ---------------------------------------------------------------------------
// jsonsv_doc.sv : top-level document handle and user API
//
//   json_doc doc = json_doc::parse_file("cfg.json");
//   if (!doc.ok) ...
//   int x = doc.get_int("database.connection_max", 1000);
//
// Writes use the same dotted paths as the accessors. They are anchored at the
// document root when called on json_doc, or at any existing node through the
// json_ref view (doc.at("server") -> writes are relative to `server`); see
// jsonsv_ref.sv. Both flavours share the static *_at primitives below, so a
// cursor reports its errors into the very same doc.errors / doc.ok.
// ---------------------------------------------------------------------------

// forward declaration: json_doc::at() hands out a node-anchored view
typedef class json_ref;

class json_doc;
  json_node  root;
  string     errors[$];
  bit        ok;

  function new();
    root = null;
    ok = 0;
  endfunction

  // -------------------------------------------------------------------------
  // construction
  // -------------------------------------------------------------------------
  static function json_doc parse_string(string text);
    json_doc d = new();
    json_parser p;
    string vmsg = validate_text(text);
    if (vmsg != "") begin
      d.errors.push_back(vmsg);
      d.ok = 0;
      return d;
    end
    p = new(strip_bom(text));
    p.parse();
    d.root   = p.root;
    d.errors = p.errors;
    d.ok     = (p.errors.size() == 0);
    return d;
  endfunction

  static function json_doc parse_file(string path);
    int fd;
    byte unsigned fbuf[8192];
    int unsigned bytes[$];
    string content;
    string vmsg;
    int n;
    json_doc d;

    content = "";
    d = new();
    fd = $fopen(path, "rb");
    if (fd == 0) begin
      d.errors.push_back($sformatf("cannot open file '%s'", path));
      return d;
    end
    while (!$feof(fd)) begin
      n = $fread(fbuf, fd);
      for (int i = 0; i < n; i++)
        bytes.push_back(fbuf[i]);
    end
    $fclose(fd);

    // validate the raw bytes before any string conversion: NUL bytes do not
    // survive string handling, so this has to happen on the byte queue
    vmsg = validate_bytes(bytes);
    if (vmsg != "") begin
      d.errors.push_back(vmsg);
      d.ok = 0;
      return d;
    end

    // assemble the text in chunks to keep the concatenation cost linear
    for (int base = 0; base < bytes.size(); base += 4096) begin
      string cs;
      int hi;
      cs = "";
      hi = (base + 4096 < bytes.size()) ? base + 4096 : bytes.size();
      for (int i = base; i < hi; i++)
        cs = {cs, ch(bytes[i])};
      content = {content, cs};
    end
    return parse_string(content);
  endfunction

  // -------------------------------------------------------------------------
  // builder: create / set / append / remove
  //
  //   json_doc d = json_doc::create();
  //   void'(d.set_string("server.host", "localhost"));
  //   void'(d.set_longint("server.port", 8080));  // parents auto-created
  //   void'(d.append_string("server.tags", "prod"));
  //   void'(d.remove("server.tags.0"));
  //   string t = d.to_json();
  //
  // Paths use the same dotted syntax as the accessors: an all-digit segment
  // (or "-" as the last segment) addresses an array, anything else an object
  // member. Missing intermediate containers are created on the way down; a
  // segment that has to pass THROUGH an existing scalar is an error (use
  // set_array/set_object/... to replace it explicitly). Every builder call
  // returns 1 on success, or 0 after recording a message in `errors` and
  // clearing `ok`; clear_errors() restores `ok` for a structurally sound doc.
  // A key cannot contain a '.' (there is no escaping); use the DOM classes
  // directly for such keys.
  //
  // The same operations exist on a sub-node: `doc.at("server")` returns a
  // json_ref whose paths are relative to that node (jsonsv_ref.sv).
  // -------------------------------------------------------------------------

  // new empty container of the given type (null for scalar types)
  static function json_node mk_container(json_type_e t);
    if (t == JSON_OBJECT) begin
      json_object o = new();
      return o;
    end
    if (t == JSON_ARRAY) begin
      json_array a = new();
      return a;
    end
    return null;
  endfunction

  static function json_object new_object();
    json_object o = new();
    return o;
  endfunction

  static function json_array new_array();
    json_array a = new();
    return a;
  endfunction

  // start a new document whose root is an empty object (default) or array
  static function json_doc create(json_type_e root_type = JSON_OBJECT);
    json_doc d = new();
    string   tn = root_type.name();
    d.root = mk_container(root_type);
    if (d.root == null) begin
      d.ok = 0;
      d.errors.push_back($sformatf(
          "json_doc::create: root type must be JSON_OBJECT or JSON_ARRAY, not '%s'",
          tn));
    end else begin
      d.ok = 1;
    end
    return d;
  endfunction

  // adopt an already built DOM node as the document root
  static function json_doc create_from(json_node root_node);
    json_doc d = new();
    d.root = root_node;
    d.ok   = (root_node != null);
    if (root_node == null)
      d.errors.push_back("json_doc::create_from: root node is null");
    return d;
  endfunction

  // drop accrued error messages; `ok` reflects whether a root exists
  function void clear_errors();
    errors.delete();
    ok = (root != null);
  endfunction

  // record a builder failure: message + ok=0, returns 0 for `return` chaining
  function bit record_error(string msg);
    errors.push_back(msg);
    ok = 0;
    return 0;
  endfunction

  // Read/write view anchored at `path` ("" = the document root). Paths taken
  // through the view are relative to that node. Returns null when the path
  // does not exist yet (create it with set_object/set_array first).
  function json_ref at(string path = "");
    json_node n = get(path);
    json_ref  r;
    if (n == null) begin
      void'(record_error($sformatf(
          "at('%s'): path does not exist (create it with set_object/set_array)",
          path)));
      return null;
    end
    r = new(this, n, path);
    return r;
  endfunction

  // -- path helpers ----------------------------------------------------------

  static function void split_path(string path, ref string parts[$]);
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

  static function string join_parts(string parts[$], int n);
    string s = "";
    for (int i = 0; i < n; i++) begin
      if (i > 0) s = {s, "."};
      s = {s, parts[i]};
    end
    return s;
  endfunction

  // index encoded in an array path segment; -1 when it is not a usable index
  static function longint seg_index(string seg);
    if (!is_all_digits(seg)) return -1;
    if (seg.len() > 18) return -1;   // would overflow longint
    return to_int(seg);
  endfunction

  static function bit wants_array(string seg);
    return (seg == "-") || is_all_digits(seg);
  endfunction

  // reject empty segments (from a leading/trailing/doubled '.') and paths that
  // are deeper than the parser's nesting limit
  static function bit path_ok(json_doc d, string parts[$], string path);
    if (parts.size() > 1000)
      return d.record_error($sformatf(
          "path '%s': %0d segments exceed the 1000-level nesting limit",
          path, parts.size()));
    foreach (parts[i])
      if (parts[i] == "")
        return d.record_error($sformatf(
            "path '%s': empty segment (leading, trailing or doubled '.')", path));
    return 1;
  endfunction

  // recursive descent: writes `val` under parts[i..], creating intermediate
  // containers. `cur` is never null on entry (existing containers are mutated
  // in place, so no parent pointer is needed).
  static function bit put_at(json_doc d, json_node cur, string parts[$], int i,
                             json_node val, string path);
    string seg  = parts[i];
    bit    last = (i == parts.size() - 1);

    if (cur.ntype == JSON_OBJECT) begin
      json_object o;
      json_node   child;
      $cast(o, cur);
      if (last) begin
        o.put(seg, val);
        return 1;
      end
      child = o.get(seg);
      if (child == null) begin
        child = mk_container(wants_array(parts[i + 1]) ? JSON_ARRAY : JSON_OBJECT);
        o.put(seg, child);
      end
      return put_at(d, child, parts, i + 1, val, path);
    end

    if (cur.ntype == JSON_ARRAY) begin
      json_array a;
      json_node  child;
      longint    idx;
      $cast(a, cur);
      if (last && seg == "-") begin
        a.add(val);
        return 1;
      end
      idx = seg_index(seg);
      if (idx < 0)
        return d.record_error($sformatf(
            "path '%s': array segment '%s' is not a non-negative index or '-'",
            path, seg));
      if (last)
        return a.set(int'(idx), val) ? 1
             : d.record_error($sformatf(
                 "path '%s': array index %0d out of range (max %0d)",
                 path, idx, json_array::MAX_INDEX));
      child = a.get(int'(idx));
      if (child == null) begin
        child = mk_container(wants_array(parts[i + 1]) ? JSON_ARRAY : JSON_OBJECT);
        if (!a.set(int'(idx), child))
          return d.record_error($sformatf(
              "path '%s': array index %0d out of range (max %0d)",
              path, idx, json_array::MAX_INDEX));
      end
      return put_at(d, child, parts, i + 1, val, path);
    end

    if (i == 0)
      return d.record_error($sformatf(
          "path '%s': the anchor node is a %s scalar; cannot hold members",
          path, cur.type_name()));
    return d.record_error($sformatf(
        "path '%s': segment '%s' is a %s scalar; %s",
        path, parts[i - 1], cur.type_name(),
        "cannot hold members (replace it with set_object/set_array first)"));
  endfunction

  // -- anchored primitives (base node + relative path) -----------------------
  // These are shared by json_doc (base = root) and json_ref (base = any node).

  static function json_node get_at(json_node base, string path);
    string parts[$];
    json_node cur = base;
    if (path == "") return cur;
    split_path(path, parts);
    foreach (parts[i]) begin
      if (cur == null) return null;
      if (cur.ntype == JSON_OBJECT) begin
        json_object o;
        $cast(o, cur);
        cur = o.get(parts[i]);
      end else if (cur.ntype == JSON_ARRAY && is_all_digits(parts[i])) begin
        json_array a;
        $cast(a, cur);
        cur = a.get(to_int(parts[i]));
      end else begin
        return null;
      end
    end
    return cur;
  endfunction

  static function bit set_at(json_doc d, json_node base, string path,
                             json_node n);
    string parts[$];
    if (n == null)
      return d.record_error($sformatf(
          "set_node('%s'): value is null (use set_null() for JSON null)", path));
    if (base == null)
      return d.record_error($sformatf(
          "set_node('%s'): anchor node is null", path));
    if (path == "") begin
      // only the document root can be swapped; a nested node has a parent
      // this view does not know about
      if (base == d.root) begin
        d.root = n;
        return 1;
      end
      return d.record_error({
          "set_node(''): can only replace the document root; use a key/index",
          " path to write below the anchor node"});
    end
    split_path(path, parts);
    if (!path_ok(d, parts, path)) return 0;
    return put_at(d, base, parts, 0, n, path);
  endfunction

  static function bit set_null_at(json_doc d, json_node base, string path);
    return set_at(d, base, path, json_value::mk_null());
  endfunction

  static function bit set_bool_at(json_doc d, json_node base, string path,
                                  bit v);
    return set_at(d, base, path, json_value::mk_bool(v));
  endfunction

  static function bit set_string_at(json_doc d, json_node base, string path,
                                    string v);
    return set_at(d, base, path, json_value::mk_string(v));
  endfunction

  static function bit set_longint_at(json_doc d, json_node base, string path,
                                     longint v);
    return set_at(d, base, path, json_value::mk_int(v));
  endfunction

  static function bit set_int_at(json_doc d, json_node base, string path, int v);
    return set_longint_at(d, base, path, v);
  endfunction

  static function bit set_real_at(json_doc d, json_node base, string path,
                                  real v);
    if (!real_is_finite(v))
      return d.record_error($sformatf(
          "set_real('%s'): %g is not representable in JSON (no NaN/Infinity)",
          path, v));
    return set_at(d, base, path, json_value::mk_real(v));
  endfunction

  static function bit set_object_at(json_doc d, json_node base, string path);
    return set_at(d, base, path, new_object());
  endfunction

  static function bit set_array_at(json_doc d, json_node base, string path);
    return set_at(d, base, path, new_array());
  endfunction

  // Append a node to the array at `path` (created when missing). With an
  // empty path the anchor node itself must be an array.
  static function bit append_at(json_doc d, json_node base, string path,
                                json_node n);
    json_array a;
    if (path == "") begin
      if (base == null)
        return d.record_error("append(''): anchor node is null");
      if (!$cast(a, base))
        return d.record_error(
            "append(''): the anchor node is not an array; give a path or use set_*()");
      if (n == null)
        return d.record_error("append(''): value is null (use append_null())");
      a.add(n);
      return 1;
    end
    return set_at(d, base, {path, ".-"}, n);
  endfunction

  static function bit append_null_at(json_doc d, json_node base, string path);
    return append_at(d, base, path, json_value::mk_null());
  endfunction

  static function bit append_bool_at(json_doc d, json_node base, string path,
                                     bit v);
    return append_at(d, base, path, json_value::mk_bool(v));
  endfunction

  static function bit append_string_at(json_doc d, json_node base, string path,
                                       string v);
    return append_at(d, base, path, json_value::mk_string(v));
  endfunction

  static function bit append_longint_at(json_doc d, json_node base, string path,
                                        longint v);
    return append_at(d, base, path, json_value::mk_int(v));
  endfunction

  static function bit append_int_at(json_doc d, json_node base, string path,
                                    int v);
    return append_longint_at(d, base, path, v);
  endfunction

  static function bit append_real_at(json_doc d, json_node base, string path,
                                     real v);
    if (!real_is_finite(v))
      return d.record_error($sformatf(
          "append_real('%s'): %g is not representable in JSON", path, v));
    return append_at(d, base, path, json_value::mk_real(v));
  endfunction

  static function bit append_object_at(json_doc d, json_node base, string path);
    return append_at(d, base, path, new_object());
  endfunction

  static function bit append_array_at(json_doc d, json_node base, string path);
    return append_at(d, base, path, new_array());
  endfunction

  // Remove the member `path` addresses (object key or array element).
  static function bit remove_at(json_doc d, json_node base, string path);
    string     parts[$];
    string     seg;
    json_node  parent;
    if (base == null)
      return d.record_error($sformatf(
          "remove('%s'): anchor node is null", path));
    if (path == "")
      return d.record_error(
          "remove(''): cannot remove the anchor node; remove it from its parent");
    split_path(path, parts);
    if (!path_ok(d, parts, path)) return 0;
    seg = parts[parts.size() - 1];
    parent = base;
    if (parts.size() > 1) parent = get_at(base, join_parts(parts, parts.size() - 1));
    if (parent == null)
      return d.record_error($sformatf("remove('%s'): path does not exist", path));

    if (parent.ntype == JSON_OBJECT) begin
      json_object o;
      $cast(o, parent);
      if (!o.del(seg))
        return d.record_error($sformatf(
            "remove('%s'): no such key '%s'", path, seg));
      return 1;
    end

    if (parent.ntype == JSON_ARRAY) begin
      json_array a;
      longint    idx;
      $cast(a, parent);
      idx = seg_index(seg);
      if (idx < 0)
        return d.record_error($sformatf(
            "remove('%s'): array segment '%s' is not a non-negative index",
            path, seg));
      if (!a.del(int'(idx)))
        return d.record_error($sformatf(
            "remove('%s'): index %0d out of range (size %0d)",
            path, idx, a.size()));
      return 1;
    end

    return d.record_error($sformatf(
        "remove('%s'): parent is a %s, not a container", path, parent.type_name()));
  endfunction

  // -- document-level writes (base = root) ------------------------------------

  function bit set_node(string path, json_node n);
    return set_at(this, root, path, n);
  endfunction

  function bit set_null(string path);
    return set_null_at(this, root, path);
  endfunction

  function bit set_bool(string path, bit v);
    return set_bool_at(this, root, path, v);
  endfunction

  function bit set_string(string path, string v);
    return set_string_at(this, root, path, v);
  endfunction

  function bit set_longint(string path, longint v);
    return set_longint_at(this, root, path, v);
  endfunction

  function bit set_int(string path, int v);
    return set_int_at(this, root, path, v);
  endfunction

  function bit set_real(string path, real v);
    return set_real_at(this, root, path, v);
  endfunction

  function bit set_object(string path);
    return set_object_at(this, root, path);
  endfunction

  function bit set_array(string path);
    return set_array_at(this, root, path);
  endfunction

  function bit append(string path, json_node n);
    return append_at(this, root, path, n);
  endfunction

  function bit append_null(string path);
    return append_null_at(this, root, path);
  endfunction

  function bit append_bool(string path, bit v);
    return append_bool_at(this, root, path, v);
  endfunction

  function bit append_string(string path, string v);
    return append_string_at(this, root, path, v);
  endfunction

  function bit append_longint(string path, longint v);
    return append_longint_at(this, root, path, v);
  endfunction

  function bit append_int(string path, int v);
    return append_int_at(this, root, path, v);
  endfunction

  function bit append_real(string path, real v);
    return append_real_at(this, root, path, v);
  endfunction

  function bit append_object(string path);
    return append_object_at(this, root, path);
  endfunction

  function bit append_array(string path);
    return append_array_at(this, root, path);
  endfunction

  function bit remove(string path);
    return remove_at(this, root, path);
  endfunction

  // -------------------------------------------------------------------------
  // lookup (base = root; the *_at variants are shared with json_ref)
  // -------------------------------------------------------------------------

  // dotted-path lookup; numeric segments index into arrays
  // e.g. get("servers.alpha.ip"), get("products.0.name")
  function json_node get(string path);
    return get_at(root, path);
  endfunction

  function bit exists(string path);
    return get(path) != null;
  endfunction

  function bit is_null(string path);
    json_node n = get(path);
    return n != null && n.ntype == JSON_NULL;
  endfunction

  static function string get_string_at(json_node base, string path,
                                       string dflt = "");
    json_node n = get_at(base, path);
    if (n != null && n.ntype == JSON_STRING) begin
      json_value v;
      $cast(v, n);
      return v.sval;
    end
    return dflt;
  endfunction

  static function longint get_longint_at(json_node base, string path,
                                         longint dflt = 0);
    json_node n = get_at(base, path);
    if (n != null && n.ntype == JSON_NUMBER) begin
      json_value v;
      $cast(v, n);
      if (v.is_int) return v.ival;
    end
    return dflt;
  endfunction

  static function int get_int_at(json_node base, string path, int dflt = 0);
    return int'(get_longint_at(base, path, dflt));
  endfunction

  static function real get_real_at(json_node base, string path, real dflt = 0.0);
    json_node n = get_at(base, path);
    if (n != null && n.ntype == JSON_NUMBER) begin
      json_value v;
      $cast(v, n);
      return v.fval;
    end
    return dflt;
  endfunction

  static function bit get_bool_at(json_node base, string path, bit dflt = 0);
    json_node n = get_at(base, path);
    if (n != null && n.ntype == JSON_BOOL) begin
      json_value v;
      $cast(v, n);
      return v.bval;
    end
    return dflt;
  endfunction

  static function json_array get_array_at(json_node base, string path);
    json_node n = get_at(base, path);
    json_array a;
    if (n != null && n.ntype == JSON_ARRAY) begin
      $cast(a, n);
      return a;
    end
    return null;
  endfunction

  static function json_object get_object_at(json_node base, string path);
    json_node n = get_at(base, path);
    json_object o;
    if (n != null && n.ntype == JSON_OBJECT) begin
      $cast(o, n);
      return o;
    end
    return null;
  endfunction

  function string get_string(string path, string dflt = "");
    return get_string_at(root, path, dflt);
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    return get_longint_at(root, path, dflt);
  endfunction

  function int get_int(string path, int dflt = 0);
    return int'(get_longint_at(root, path, dflt));
  endfunction

  function real get_real(string path, real dflt = 0.0);
    return get_real_at(root, path, dflt);
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    return get_bool_at(root, path, dflt);
  endfunction

  function json_array get_array(string path);
    return get_array_at(root, path);
  endfunction

  function json_object get_object(string path);
    return get_object_at(root, path);
  endfunction

  // -------------------------------------------------------------------------
  // serialization / debug dump
  // -------------------------------------------------------------------------
  function string to_json();
    return json_enc::encode(root);
  endfunction

  function string to_json_pretty();
    return json_enc::encode_pretty(root);
  endfunction

  // Write the document to a file (pretty-printed by default; pass
  // pretty=0 for compact form). Returns 1 on success; on failure an error
  // message is appended to `errors` and 0 is returned.
  function bit write_file(string path, bit pretty = 1);
    int fd;
    fd = $fopen(path, "w");
    if (fd == 0) begin
      errors.push_back($sformatf("cannot open file '%s' for writing", path));
      return 0;
    end
    if (pretty) $fwrite(fd, "%s\n", to_json_pretty());
    else        $fwrite(fd, "%s\n", to_json());
    $fclose(fd);
    return 1;
  endfunction

  function void dump();
    $display("---- JSON document ----");
    $display("%s", json_enc::encode_pretty(root));
    $display("-----------------------");
  endfunction
endclass
