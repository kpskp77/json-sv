// ---------------------------------------------------------------------------
// tb_build.sv : self-checking testbench for the builder API
//
//   json_doc::create / create_from
//   set_{node,null,bool,string,longint,int,real,object,array}
//   append{,_null,_bool,_string,_longint,_int,_real,_object,_array}
//   remove, clear_errors, error recording, array padding, key order,
//   real text formatting, round-trip through text and through a file
//
// No plusargs: everything is generated in-process (write_file lands in build/
// because the justfile runs the simulation from there).
// ---------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_build;
  import jsonsv_pkg::*;

  int n_errors = 0;
  int n_checks = 0;

  function automatic void check(bit cond, string msg);
    n_checks++;
    if (cond) $display("  [ok] %s", msg);
    else begin
      n_errors++;
      $display("  [FAILED] %s", msg);
    end
  endfunction

  // NOTE: module-level functions are static by default; never initialize
  // locals from arguments in the declaration (it would run at time 0).
  function automatic void check_json(json_doc doc, string exp, string msg);
    string got;
    got = doc.to_json();
    check(got == exp, $sformatf("%s: %s (got %s)", msg, exp, got));
  endfunction

  function automatic void check_str(json_doc doc, string path, string exp);
    string got;
    got = doc.get_string(path, "<MISSING>");
    check(got == exp, $sformatf("%s == \"%s\" (got \"%s\")", path, exp, got));
  endfunction

  function automatic void check_int(json_doc doc, string path, longint exp);    longint got;
    got = doc.get_longint(path, 64'h7FFF_FFFF_FFFF_FFFF);
    check(got == exp, $sformatf("%s == %0d (got %0d)", path, exp, got));
  endfunction

  // last n characters of s (SV substr() argument semantics vary by tool)
  function automatic string right_str(string s, int n);
    string r = "";
    if (n <= 0 || n > s.len()) return s;
    for (int i = s.len() - n; i < s.len(); i++) r = {r, ch(s.getc(i))};
    return r;
  endfunction

  initial begin
    json_doc    d, r, q, deep, back, fil, bad, pd;
    json_object srv, so;
    json_array  arr;
    json_ref    s, t, s2, badr;
    string      p, tjson;
    real        pos_inf, qnan, third;

    // --- create: empty document ------------------------------------------------
    $display("== create ==");
    d = json_doc::create();
    check(d.ok, "create() leaves ok set");
    check(d.root != null && d.root.ntype == JSON_OBJECT,
          "create() default root is an object");
    check_json(d, "{}", "empty object");

    r = json_doc::create(JSON_ARRAY);
    check(r.ok && r.root.ntype == JSON_ARRAY, "create(JSON_ARRAY) root is an array");
    check_json(r, "[]", "empty array");

    bad = json_doc::create(JSON_STRING);
    check(!bad.ok && bad.errors.size() == 1,
          "create(JSON_STRING) is rejected with an error");
    $display("         %s", bad.errors[0]);

    // --- typed setters, nested parents auto-created -----------------------------
    $display("== typed setters ==");
    check(d.set_string("server.host", "localhost"), "set_string(server.host)");
    check(d.set_longint("server.port", 8080), "set_longint(server.port)");
    check(d.set_bool("server.enabled", 1), "set_bool(server.enabled)");
    check(d.set_null("server.fallback"), "set_null(server.fallback)");
    check(d.set_real("limits.ratio", 0.1), "set_real(limits.ratio)");
    check(d.set_int("limits.retries", 3), "set_int(limits.retries)");
    check(d.ok && d.errors.size() == 0, "no errors after successful writes");
    check_json(d,
      {"{\"server\":{\"host\":\"localhost\",\"port\":8080,\"enabled\":true,",
       "\"fallback\":null},\"limits\":{\"ratio\":0.1,\"retries\":3}}"},
      "built document (compact)");
    check_str(d, "server.host", "localhost");
    check_int(d, "server.port", 8080);
    check(d.get_bool("server.enabled", 0) == 1, "get_bool round-trips");
    check(d.is_null("server.fallback"), "is_null on a built null");
    check(d.get_real("limits.ratio", -1.0) == 0.1, "get_real round-trips");

    check(d.to_json_pretty().getc(0) == "{", "to_json_pretty works on a built doc");
    check(d.to_json_pretty().len() > d.to_json().len(),
          "pretty output is longer than compact");

    // --- append: arrays grow, missing array is created --------------------------
    $display("== append ==");
    check(d.append_string("server.tags", "prod"), "append_string creates the array");
    check(d.append_string("server.tags", "edge"), "append_string second element");
    check(d.append_longint("nums", 1), "append_longint creates a root-level array");
    check(d.append_longint("nums", 2), "append_longint second element");
    check(d.append_bool("nums", 1), "append_bool into an array");
    check(d.append_null("nums"), "append_null into an array");
    check(d.append_real("nums", 2.5), "append_real into an array");
    check(d.append_array("nums"), "append_array into an array");
    check(d.append_object("nums"), "append_object into an array");
    arr = d.get_array("nums");
    check(arr != null && arr.size() == 7, "array has 7 elements");
    check(arr.items[0].ntype == JSON_NUMBER && arr.items[4].ntype == JSON_NUMBER &&
          arr.items[5].ntype == JSON_ARRAY && arr.items[6].ntype == JSON_OBJECT,
          "appended element types are as requested");
    check(arr.items[2].ntype == JSON_BOOL && arr.items[3].ntype == JSON_NULL,
          "appended bool/null types are as requested");
    check(d.get_array("server.tags").size() == 2, "nested array has 2 elements");

    // --- numeric path segments index arrays; gaps are padded with null ----------
    $display("== array indexes ==");
    check(d.set_string("sparse.2", "x"), "set_string with a numeric segment");
    arr = d.get_array("sparse");
    check(arr != null && arr.size() == 3, "array padded to index 2");
    check(arr.items[0].ntype == JSON_NULL && arr.items[1].ntype == JSON_NULL,
          "gap elements are JSON nulls");
    check_str(d, "sparse.2", "x");
    check(d.set_string("sparse.2", "y"), "overwriting an element succeeds");
    check_str(d, "sparse.2", "y");
    check(d.get_array("sparse").size() == 3, "overwrite does not grow the array");

    // too-large index is refused instead of allocating
    check(!d.set_string("sparse.999999999", "nope"), "huge array index rejected");
    check(d.errors[d.errors.size() - 1].len() > 0, "rejection records a message");
    $display("         %s", d.errors[d.errors.size() - 1]);
    d.clear_errors();
    check(d.ok, "clear_errors() restores ok");

    // --- replacing a value keeps key order and does not duplicate keys ----------
    $display("== overwrite ==");
    check(d.set_string("server.host", "example.com"), "overwrite existing key");
    srv = d.get_object("server");
    check(srv.keys.size() == 5, "object size unchanged after overwrite");
    check(srv.keys[0] == "host" && srv.keys[4] == "tags",
          "key order preserved after overwrite");
    check_str(d, "server.host", "example.com");

    // --- explicit empty containers ---------------------------------------------
    $display("== empty containers ==");
    check(d.set_array("empty.list"), "set_array");
    check(d.set_object("empty.obj"), "set_object");
    check(d.get("empty.list") != null && d.get("empty.list").ntype == JSON_ARRAY,
          "set_array installed an array");
    check(d.get("empty.obj") != null && d.get("empty.obj").ntype == JSON_OBJECT,
          "set_object installed an object");
    check(d.to_json().len() > 0 &&
          d.get_array("empty.list").size() == 0, "installed array is empty");

    // --- hand-built DOM subtree ------------------------------------------------
    so = new();
    so.put("a", json_value::mk_int(7));
    so.put("b", json_value::mk_string("two"));
    check(d.set_node("manual", so), "set_node inserts a hand-built subtree");
    check_int(d, "manual.a", 7);
    check_str(d, "manual.b", "two");

    // --- remove ----------------------------------------------------------------
    $display("== remove ==");
    check(d.remove("server.fallback"), "remove an object key");
    check(!d.exists("server.fallback"), "removed key is gone");
    check(d.get_object("server").keys.size() == 4, "object shrank by one");
    check(d.remove("limits.ratio"), "remove a nested key");
    check(!d.exists("limits.ratio"), "nested key is gone");
    check(d.remove("nums.6"), "remove the last array element");
    check(d.get_array("nums").size() == 6, "array shrank by one");
    check(d.remove("nums.0"), "remove the first array element");
    check_int(d, "nums.0", 2);
    check(!d.remove("server.nope"), "removing a missing key returns 0");
    check(!d.remove("server.host.deeper"), "removing through a scalar returns 0");
    check(!d.remove(""), "removing the root returns 0");
    check(!d.remove("nums.x"), "non-numeric array segment is rejected");
    foreach (d.errors[i]) $display("         %s", d.errors[i]);
    check(d.errors.size() == 4, "every failed remove recorded one error");
    d.clear_errors();
    check(d.ok, "clear_errors() after remove failures");

    // --- error handling --------------------------------------------------------
    $display("== errors ==");
    check(!d.set_node("x", null), "set_node(null) is rejected");
    check(d.errors.size() == 1 && !d.ok, "rejection recorded and ok cleared");
    check(!d.set_string("a..b", "v"), "doubled dot is rejected");
    check(!d.set_string("a.", "v"), "trailing dot is rejected");
    check(!d.set_string(".a", "v"), "leading dot is rejected");
    check(d.set_string("scalar", "s"), "write a scalar");
    check(!d.set_string("scalar.x", "y"), "descending into a scalar is rejected");
    check(!d.set_array("scalar.x"), "set_array through a scalar is rejected");
    check_str(d, "scalar", "s");
    check(d.errors.size() == 6, "all six rejected writes recorded");
    foreach (d.errors[i]) $display("         %s", d.errors[i]);
    d.clear_errors();

    // a built document that had failed writes is still serializable
    check(d.to_json().len() > 0, "document still serializes after errors");

    // --- root replacement ------------------------------------------------------
    $display("== root replacement ==");
    q = json_doc::create();
    check(q.set_node("", json_value::mk_string("root")), "set_node('') replaces root");
    check_json(q, "\"root\"", "root replaced by a string");
    check(!q.set_string("a.b", "c"), "cannot descend into a scalar root");
    q.clear_errors();
    q = json_doc::create(JSON_ARRAY);
    check(q.append_longint("", 1), "append_longint('') on an array root");
    check(q.append_string("", "two"), "append_string('') on an array root");
    check_json(q, "[1,\"two\"]", "root array contents");
    q = json_doc::create();
    check(!q.append_longint("", 1), "append on an object root is rejected");
    $display("         %s", q.errors[0]);
    q.clear_errors();

    // --- reals: shortest exact text --------------------------------------------
    $display("== reals ==");
    q = json_doc::create();
    check(q.set_real("a", 0.1), "set_real(0.1)");
    check_json(q, "{\"a\":0.1}", "0.1 is not expanded to 17 digits");
    third = 1.0 / 3.0;
    check(q.set_real("b", third), "set_real(1/3)");
    check(q.get_real("b", 0.0) == third, "1/3 survives the text round-trip");
    check(q.set_real("c", 1.0e-300), "set_real(1e-300)");
    check(q.get_real("c", 0.0) == 1.0e-300, "1e-300 survives the text round-trip");
    check(q.set_real("d", -2.5), "set_real(-2.5)");
    check(q.get_real("d", 0.0) == -2.5, "-2.5 survives the text round-trip");

    // NaN / inf are not JSON numbers
    pos_inf = $bitstoreal(64'h7FF0_0000_0000_0000);
    qnan    = $bitstoreal(64'h7FF8_0000_0000_0000);
    check(!q.set_real("e", pos_inf), "+inf is rejected");
    check(!q.append_real("e", pos_inf), "append +inf is rejected");
    check(!q.set_real("e", qnan), "NaN is rejected");
    check(!real_is_finite(pos_inf) && !real_is_finite(qnan) &&
          real_is_finite(0.0), "real_is_finite classifies inf/NaN/finite");
    foreach (q.errors[i]) $display("         %s", q.errors[i]);
    check(q.errors.size() == 3, "each rejected real recorded one error");
    q.clear_errors();

    // --- round-trip through text -----------------------------------------------
    $display("== round-trip ==");
    back = json_doc::parse_string(d.to_json());
    check(back.ok, "built document parses back");
    check(back.to_json() == d.to_json(), "re-serialization is byte-identical");
    check_str(back, "server.host", "example.com");
    check(back.get_array("nums").size() == d.get_array("nums").size(),
          "array size survives the round-trip");

    // --- round-trip through a file (cwd is build/) ------------------------------
    $display("== write_file ==");
    check(d.write_file("build_write.json"), "write_file on a built document");
    fil = json_doc::parse_file("build_write.json");
    check(fil.ok, "written file parses back");
    check(fil.to_json() == d.to_json(), "file round-trip is byte-identical");
    check(d.write_file("build_write_min.json", 0), "write_file compact");
    fil = json_doc::parse_file("build_write_min.json");
    check(fil.ok && fil.to_json() == d.to_json(), "compact file round-trip");

    // --- node-anchored cursor (json_ref) ---------------------------------------
    $display("== json_ref cursor ==");
    d = json_doc::create();
    check(d.set_object("server"), "fresh document for the cursor tests");
    s = d.at("server");
    check(s != null, "at('server') returns a cursor");
    check(s.where() == "server", "cursor remembers where it was created");
    check(s.owner() == d, "cursor knows its owning document");
    check(s.handle() == d.get("server"), "handle() is the anchor node");

    check(s.set_string("host", "localhost"), "cursor set_string is relative");
    check_str(d, "server.host", "localhost");
    check(!d.exists("host"), "cursor write did not touch a root-level key");
    check(s.set_longint("tls.port", 443), "cursor auto-creates intermediate objects");
    check_int(d, "server.tls.port", 443);
    check(s.append_string("tags", "prod"), "cursor append_string creates the array");
    check_str(d, "server.tags.0", "prod");
    check(s.set_null("idle"), "cursor set_null");
    check(d.is_null("server.idle"), "server.idle is JSON null");

    t = d.at("server.tags");
    check(t != null && t.size() == 1, "cursor onto an array reports its size");
    check(t.append_string("", "edge"), "append('') targets the anchor array itself");
    check(t.size() == 2 && t.get_string("1") == "edge", "appended at the end");
    tjson = t.to_json();
    check(tjson == "[\"prod\",\"edge\"]",
          $sformatf("cursor serializes its subtree only (got %s)", tjson));

    s2 = s.at("tls");
    check(s2 != null && s2.where() == "server.tls", "chained at() builds a deeper cursor");
    check(s2.get_int("port") == 443, "reads through a chained cursor");
    check(s2.set_string("mode", "off"), "writes through a chained cursor");
    check_str(d, "server.tls.mode", "off");

    check(s.remove("tls.port"), "cursor remove is relative");
    check(!d.exists("server.tls.port"), "removed below the anchor node");
    check(s.exists("tls.mode"), "sibling of the removed key survives");

    // error reporting: failures land in the owning document, tagged with the view
    check(!s.set_string("host.deep", "x"), "write through a scalar fails");
    check(d.ok == 0 && d.errors.size() > 0, "failure recorded in doc.errors");
    p = d.errors[d.errors.size() - 1];
    check(p.len() > 13 && right_str(p, 13) == "[at 'server']",
          $sformatf("error carries the cursor location (got \"%s\")", p));
    d.clear_errors();

    check(!s.set_object(""), "cursor cannot replace its own anchor node");
    p = d.errors[d.errors.size() - 1];
    check(p.len() > 0 && d.ok == 0, "anchor replacement is a recorded error");
    d.clear_errors();

    badr = d.at("no_such_node");
    check(badr == null, "at() on a missing path returns null");
    check(d.errors.size() > 0 && d.ok == 0, "... after recording the failure");
    d.clear_errors();

    // a cursor on a parsed document edits in place
    $display("== cursor on parsed document ==");
    pd = json_doc::parse_string("{\"a\":{\"b\":1},\"keep\":true}");
    check(pd.ok, "parsed for cursor editing");
    s = pd.at("a");
    check(s.set_string("c", "added"), "cursor writes into a parsed document");
    check(pd.get_int("a.b") == 1 && pd.get_bool("keep"),
          "untouched siblings are unchanged");
    check(pd.to_json() == "{\"a\":{\"b\":1,\"c\":\"added\"},\"keep\":true}",
          $sformatf("edited doc serializes as expected (got %s)", pd.to_json()));

    // --- deep path -------------------------------------------------------------
    $display("== deep path ==");
    deep = json_doc::create();
    p = "l0";
    for (int i = 1; i < 200; i++) p = {p, $sformatf(".l%0d", i)};
    check(deep.set_string(p, "leaf"), "200-level path builds");
    check_str(deep, p, "leaf");
    check(deep.remove(p), "200-level path removes");
    check(deep.ok, "deep path left no errors");

    // --- summary ----------------------------------------------------------------
    $display("== summary: %0d checks, %0d errors ==", n_checks, n_errors);
    if (n_errors == 0) begin
      $display("TEST PASSED");
      $finish;
    end else begin
      $display("TEST FAILED");
      $fatal(1);
    end
  end

endmodule
