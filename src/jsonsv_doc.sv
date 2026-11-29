// ---------------------------------------------------------------------------
// jsonsv_doc.sv : top-level document handle and user API
//
//   json_doc doc = json_doc::parse_file("cfg.json");
//   if (!doc.ok) ...
//   int x = doc.get_int("database.connection_max", 1000);
// ---------------------------------------------------------------------------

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
  // lookup
  // -------------------------------------------------------------------------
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

  // dotted-path lookup; numeric segments index into arrays
  // e.g. get("servers.alpha.ip"), get("products.0.name")
  function json_node get(string path);
    string parts[$];
    json_node cur = root;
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

  function bit exists(string path);
    return get(path) != null;
  endfunction

  function bit is_null(string path);
    json_node n = get(path);
    return n != null && n.ntype == JSON_NULL;
  endfunction

  function string get_string(string path, string dflt = "");
    json_node n = get(path);
    if (n != null && n.ntype == JSON_STRING) begin
      json_value v;
      $cast(v, n);
      return v.sval;
    end
    return dflt;
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    json_node n = get(path);
    if (n != null && n.ntype == JSON_NUMBER) begin
      json_value v;
      $cast(v, n);
      if (v.is_int) return v.ival;
    end
    return dflt;
  endfunction

  function int get_int(string path, int dflt = 0);
    return int'(get_longint(path, dflt));
  endfunction

  function real get_real(string path, real dflt = 0.0);
    json_node n = get(path);
    if (n != null && n.ntype == JSON_NUMBER) begin
      json_value v;
      $cast(v, n);
      return v.fval;
    end
    return dflt;
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    json_node n = get(path);
    if (n != null && n.ntype == JSON_BOOL) begin
      json_value v;
      $cast(v, n);
      return v.bval;
    end
    return dflt;
  endfunction

  function json_array get_array(string path);
    json_node n = get(path);
    json_array a;
    if (n != null && n.ntype == JSON_ARRAY) begin
      $cast(a, n);
      return a;
    end
    return null;
  endfunction

  function json_object get_object(string path);
    json_node n = get(path);
    json_object o;
    if (n != null && n.ntype == JSON_OBJECT) begin
      $cast(o, n);
      return o;
    end
    return null;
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
