// ---------------------------------------------------------------------------
// jsonsv_ref.sv : node-anchored reader/writer view over a parsed document
//
// A json_ref is a cursor onto one existing DOM node. Every path it takes is
// relative to that node, so writes can be rooted anywhere in the tree instead
// of only at the document root:
//
//   json_doc d = json_doc::parse_string(text);   // or json_doc::create()
//   json_ref s = d.at("server");
//   if (s == null) ...                           // path did not exist
//   void'(s.set_string("host", "localhost"));    // -> server.host
//   void'(s.set_longint("port", 8080));          // -> server.port
//   void'(s.append_string("tags", "prod"));      // -> server.tags[0]
//   void'(s.remove("port"));                     // -> drop server.port
//
//   json_ref t = s.at("tags");                   // cursor onto the array
//   void'(t.append_string("", "edge"));          // append to the array itself
//   int n = t.size();
//
// Paths, auto-creation of intermediate containers, array handling and the
// error rules are exactly those of json_doc (see the builder notes there);
// errors are still recorded in the owning document (doc.errors / doc.ok).
// The cursor never re-seats itself: writes that would have to change the
// anchor node's own slot in its parent are rejected (use the parent's cursor,
// or json_doc with an absolute path).
//
// `handle()` returns the raw json_node, `where()` / `owner()` the position and
// the document. Create cursors with json_doc::at() rather than `new`.
// ---------------------------------------------------------------------------

class json_ref;
  json_doc  doc;    // owning document (error sink)
  json_node node;   // anchor node, never modified by this class
  string    base;   // path of `node` from the document root (context only)

  function new(json_doc d, json_node n, string base_path = "");
    doc  = d;
    node = n;
    base = base_path;
  endfunction

  // -- introspection ---------------------------------------------------------
  function json_node handle();
    return node;
  endfunction

  function string where();
    return base;
  endfunction

  function json_doc owner();
    return doc;
  endfunction

  // `path` expressed from the document root (base is "" for the root itself)
  function string abs_path(string path = "");
    if (base == "") return path;
    if (path == "") return base;
    return {base, ".", path};
  endfunction

  // append the view's location to the a failed write's message, so the error
  // reads "... [at 'server']" instead of pointing at a root-relative path
  function bit tag(bit ok_flag);
    int last;
    if (!ok_flag && base != "" && doc != null && doc.errors.size() > 0) begin
      last = doc.errors.size() - 1;
      doc.errors[last] = {doc.errors[last], " [at '", base, "']"};
    end
    return ok_flag;
  endfunction

  // -- lookup (relative to the anchor node) ----------------------------------
  function json_node get(string path = "");
    return json_doc::get_at(node, path);
  endfunction

  function bit exists(string path = "");
    return get(path) != null;
  endfunction

  function bit is_null(string path = "");
    json_node n = get(path);
    return n != null && n.ntype == JSON_NULL;
  endfunction

  function string get_string(string path, string dflt = "");
    return json_doc::get_string_at(node, path, dflt);
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    return json_doc::get_longint_at(node, path, dflt);
  endfunction

  function int get_int(string path, int dflt = 0);
    return int'(json_doc::get_longint_at(node, path, dflt));
  endfunction

  function real get_real(string path, real dflt = 0.0);
    return json_doc::get_real_at(node, path, dflt);
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    return json_doc::get_bool_at(node, path, dflt);
  endfunction

  function json_array get_array(string path);
    return json_doc::get_array_at(node, path);
  endfunction

  function json_object get_object(string path);
    return json_doc::get_object_at(node, path);
  endfunction

  // size()/at_index() shortcuts when the anchor node itself is the container
  function int size();
    json_array  a;
    json_object o;
    if (node == null) return 0;
    if ($cast(a, node)) return a.size();
    if ($cast(o, node)) return o.size();
    return 0;
  endfunction

  // child view one level down (path may be deeper: it is resolved first)
  function json_ref at(string path = "");
    json_node n = get(path);
    json_ref  r;
    if (n == null) begin
      void'(doc.record_error($sformatf(
          "at('%s'): path does not exist (create it with set_object/set_array)",
          abs_path(path))));
      return null;
    end
    r = new(doc, n, abs_path(path));
    return r;
  endfunction

  // -- writes (relative to the anchor node) ----------------------------------
  function bit set_node(string path, json_node n);
    return tag(json_doc::set_at(doc, node, path, n));
  endfunction

  function bit set_null(string path);
    return tag(json_doc::set_null_at(doc, node, path));
  endfunction

  function bit set_bool(string path, bit v);
    return tag(json_doc::set_bool_at(doc, node, path, v));
  endfunction

  function bit set_string(string path, string v);
    return tag(json_doc::set_string_at(doc, node, path, v));
  endfunction

  function bit set_longint(string path, longint v);
    return tag(json_doc::set_longint_at(doc, node, path, v));
  endfunction

  function bit set_int(string path, int v);
    return tag(json_doc::set_int_at(doc, node, path, v));
  endfunction

  function bit set_real(string path, real v);
    return tag(json_doc::set_real_at(doc, node, path, v));
  endfunction

  function bit set_object(string path);
    return tag(json_doc::set_object_at(doc, node, path));
  endfunction

  function bit set_array(string path);
    return tag(json_doc::set_array_at(doc, node, path));
  endfunction

  function bit append(string path, json_node n);
    return tag(json_doc::append_at(doc, node, path, n));
  endfunction

  function bit append_null(string path);
    return tag(json_doc::append_null_at(doc, node, path));
  endfunction

  function bit append_bool(string path, bit v);
    return tag(json_doc::append_bool_at(doc, node, path, v));
  endfunction

  function bit append_string(string path, string v);
    return tag(json_doc::append_string_at(doc, node, path, v));
  endfunction

  function bit append_longint(string path, longint v);
    return tag(json_doc::append_longint_at(doc, node, path, v));
  endfunction

  function bit append_int(string path, int v);
    return tag(json_doc::append_int_at(doc, node, path, v));
  endfunction

  function bit append_real(string path, real v);
    return tag(json_doc::append_real_at(doc, node, path, v));
  endfunction

  function bit append_object(string path);
    return tag(json_doc::append_object_at(doc, node, path));
  endfunction

  function bit append_array(string path);
    return tag(json_doc::append_array_at(doc, node, path));
  endfunction

  function bit remove(string path);
    return tag(json_doc::remove_at(doc, node, path));
  endfunction

  // -- serialization ---------------------------------------------------------
  // the anchor subtree, not the whole document
  function string to_json();
    return json_enc::encode(node);
  endfunction

  function string to_json_pretty();
    return json_enc::encode_pretty(node);
  endfunction

  function void dump();
    $display("---- JSON node (%s) ----", base == "" ? "<root>" : base);
    $display("%s", json_enc::encode_pretty(node));
    $display("-----------------------");
  endfunction
endclass
