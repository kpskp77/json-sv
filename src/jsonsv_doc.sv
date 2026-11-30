// ---------------------------------------------------------------------------
// jsonsv_doc.sv : top-level document handle and user API
//
//   json_doc doc = json_doc::parse_file("cfg.json");
//   if (!doc.ok) ...
//   int x = doc.get_int("database.connection_max", 1000);
//
// Writes use the same dotted paths as the accessors, anchored at the document
// root. The same getters and setters exist on every node (see jsonsv_dom.sv),
// so `doc.at("server")` hands back a node whose paths are relative to it and
// whose failures land in this very doc.errors / doc.ok: json_doc is a json_err,
// and each node carries a handle to it.
// ---------------------------------------------------------------------------

class json_doc extends json_err;
  json_node root;

  function new();
    root = null;
    ok   = 0;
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
    if (d.root != null) d.root.attach(d);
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
  // These are facades over json_node (jsonsv_dom.sv); a node returned by
  // at()/get_object()/get_array() offers the identical API relative to itself.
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
      d.root.attach(d);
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
    else
      root_node.attach(d);
    return d;
  endfunction

  // drop accrued error messages; `ok` reflects whether a root exists
  virtual function void clear_errors();
    errors.delete();
    ok = (root != null);
  endfunction

  // replace the whole root node (a builder path of "" on the document)
  function bit swap_root(json_node n);
    root = n;
    if (root != null) root.attach(this);
    return 1;
  endfunction

  // report a write that needs a root the document does not have
  function bit no_root(string op, string path);
    return record_error($sformatf(
        "%s('%s'): the document has no root", op, path));
  endfunction

  // -------------------------------------------------------------------------
  // lookup (anchored at root)
  // -------------------------------------------------------------------------

  // dotted-path lookup; numeric segments index into arrays
  // e.g. get("servers.alpha.ip"), get("products.0.name")
  function json_node get(string path);
    if (root == null) return null;
    return root.lookup(path);
  endfunction

  // get() plus a recorded error when the path is missing
  function json_node at(string path = "");
    if (root == null) begin
      void'(no_root("at", path));
      return null;
    end
    return root.at(path);
  endfunction

  function bit exists(string path);
    return get(path) != null;
  endfunction

  function bit is_null(string path);
    json_node n = get(path);
    return (n != null && n.ntype == JSON_NULL);
  endfunction

  // -------------------------------------------------------------------------
  // typed reads (defaults on a missing key or a type mismatch)
  // -------------------------------------------------------------------------
  function string get_string(string path, string dflt = "");
    json_node n = get(path);
    if (n == null) return dflt;
    return n.as_string(dflt);
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    json_node n = get(path);
    if (n == null) return dflt;
    return n.as_longint(dflt);
  endfunction

  function int get_int(string path, int dflt = 0);
    return int'(get_longint(path, longint'(dflt)));
  endfunction

  function real get_real(string path, real dflt = 0.0);
    json_node n = get(path);
    if (n == null) return dflt;
    return n.as_real(dflt);
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    json_node n = get(path);
    if (n == null) return dflt;
    return n.as_bool(dflt);
  endfunction

  function json_array get_array(string path);
    json_node n = get(path);
    if (n == null) return null;
    return n.get_array("");
  endfunction

  function json_object get_object(string path);
    json_node n = get(path);
    if (n == null) return null;
    return n.get_object("");
  endfunction

  // -------------------------------------------------------------------------
  // writes (anchored at root; "" replaces the root)
  // -------------------------------------------------------------------------
  function bit set_node(string path, json_node n);
    if (path == "") begin
      if (n == null)
        return record_error(
            "set_node(''): value is null (use set_null() for JSON null)");
      return swap_root(n);
    end
    if (root == null) return no_root("set_node", path);
    return root.set_node(path, n);
  endfunction

  function bit set_null(string path);
    if (path == "") return swap_root(json_value::mk_null());
    if (root == null) return no_root("set_null", path);
    return root.set_null(path);
  endfunction

  function bit set_bool(string path, bit v);
    if (path == "") return swap_root(json_value::mk_bool(v));
    if (root == null) return no_root("set_bool", path);
    return root.set_bool(path, v);
  endfunction

  function bit set_string(string path, string v);
    if (path == "") return swap_root(json_value::mk_string(v));
    if (root == null) return no_root("set_string", path);
    return root.set_string(path, v);
  endfunction

  function bit set_longint(string path, longint v);
    if (path == "") return swap_root(json_value::mk_int(v));
    if (root == null) return no_root("set_longint", path);
    return root.set_longint(path, v);
  endfunction

  function bit set_int(string path, int v);
    return set_longint(path, longint'(v));
  endfunction

  function bit set_real(string path, real v);
    if (path == "") begin
      if (!real_is_finite(v))
        return record_error($sformatf(
            "set_real(''): %g is not representable in JSON (no NaN/Infinity)", v));
      return swap_root(json_value::mk_real(v));
    end
    if (root == null) return no_root("set_real", path);
    return root.set_real(path, v);
  endfunction

  function bit set_object(string path);
    if (path == "") begin
      json_object o = new();
      return swap_root(o);
    end
    if (root == null) return no_root("set_object", path);
    return root.set_object(path);
  endfunction

  function bit set_array(string path);
    if (path == "") begin
      json_array a = new();
      return swap_root(a);
    end
    if (root == null) return no_root("set_array", path);
    return root.set_array(path);
  endfunction

  // append into the array at `path` (created when missing); "" appends to the
  // root itself, which must be an array
  function bit append(string path, json_node n);
    if (root == null) return no_root("append", path);
    return root.append(path, n);
  endfunction

  function bit append_null(string path);
    return append(path, json_value::mk_null());
  endfunction

  function bit append_bool(string path, bit v);
    return append(path, json_value::mk_bool(v));
  endfunction

  function bit append_string(string path, string v);
    return append(path, json_value::mk_string(v));
  endfunction

  function bit append_longint(string path, longint v);
    return append(path, json_value::mk_int(v));
  endfunction

  function bit append_int(string path, int v);
    return append_longint(path, longint'(v));
  endfunction

  function bit append_real(string path, real v);
    if (!real_is_finite(v))
      return record_error($sformatf(
          "append_real('%s'): %g is not representable in JSON", path, v));
    return append(path, json_value::mk_real(v));
  endfunction

  function bit append_object(string path);
    json_object o = new();
    return append(path, o);
  endfunction

  function bit append_array(string path);
    json_array a = new();
    return append(path, a);
  endfunction

  function bit remove(string path);
    if (root == null) return no_root("remove", path);
    return root.remove(path);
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
    if (fd == 0)
      return record_error($sformatf("cannot open file '%s' for writing", path));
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
