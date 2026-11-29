// ---------------------------------------------------------------------------
// tb_api.sv : self-checking testbench for the jsonsv public API
//
//   +JSON=<path>   parse a different main file (default tests/api/example.json)
//   +SKIP_NEG      skip the negative (must-fail) test files
// ---------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_api;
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
  function automatic void check_str(json_doc doc, string path, string exp);
    string got;
    got = doc.get_string(path, "<MISSING>");
    check(got == exp, $sformatf("%s == \"%s\" (got \"%s\")", path, exp, got));
  endfunction

  function automatic void check_int(json_doc doc, string path, longint exp);
    longint got;
    got = doc.get_longint(path, 64'h7FFF_FFFF_FFFF_FFFF);
    check(got == exp, $sformatf("%s == %0d (got %0d)", path, exp, got));
  endfunction

  function automatic void check_real(json_doc doc, string path, real exp);
    real got;
    got = doc.get_real(path, -1.0e300);
    check(got == exp, $sformatf("%s == %g (got %g)", path, exp, got));
  endfunction

  task automatic expect_parse_error(string path);
    json_doc d = json_doc::parse_file(path);
    if (d.ok) begin
      n_errors++;
      $display("  [FAILED] expected parse error for %s, but parse succeeded", path);
    end else begin
      $display("  [ok] %s correctly rejected:", path);
      foreach (d.errors[i])
        $display("         %s", d.errors[i]);
    end
  endtask

  initial begin
    string path, testdir;
    json_doc doc;
    string s;
    json_node n;
    json_object o;

    if (!$value$plusargs("JSON=%s", path))
      path = "tests/api/example.json";
    if (!$value$plusargs("TESTDIR=%s", testdir))
      testdir = "tests/api";

    $display("== parsing %s ==", path);
    doc = json_doc::parse_file(path);
    if (!doc.ok) begin
      foreach (doc.errors[i])
        $display("PARSE ERROR: %s", doc.errors[i]);
      $display("TEST FAILED (parse errors)");
      $fatal(1);
    end

    doc.dump();

    $display("== running checks ==");

    // --- basic values -------------------------------------------------------
    check_str(doc, "title", "JSON Example");
    check_str(doc, "owner.name", "Tom Preston-Werner");
    check(doc.get_bool("database.enabled"), "database.enabled is true");
    check_int(doc, "database.connection_max", 5000);
    check(doc.get_string("no.such.key", "dflt") == "dflt", "missing key returns default");
    check(!doc.exists("no.such.key"), "exists() is false for missing key");
    check(doc.exists("title"), "exists() is true for present key");

    // --- null ----------------------------------------------------------------
    check(doc.is_null("database.fallback"), "database.fallback is null");
    check(!doc.is_null("database.enabled"), "database.enabled is not null");
    n = doc.get("database.fallback");
    check(n != null && n.ntype == JSON_NULL, "null node type");

    // --- arrays --------------------------------------------------------------
    check(doc.get_array("database.ports") != null &&
          doc.get_array("database.ports").size() == 3, "ports size 3");
    check_int(doc, "database.ports.1", 8001);
    check_str(doc, "database.data.0.1", "phi");
    check_real(doc, "database.data.1.0", 3.14);
    check_str(doc, "clients.hosts.0", "alpha");
    check_int(doc, "nested.arr.1.1", 4);

    // --- objects -------------------------------------------------------------
    check_real(doc, "database.temp_targets.cpu", 79.5);
    check_real(doc, "database.temp_targets.case", 72.0);
    check_int(doc, "nested.deep.a.b", 42);
    check_str(doc, "servers.alpha.ip", "10.0.0.1");
    check_str(doc, "servers.beta.role", "backend");

    // --- arrays of objects -----------------------------------------------------
    check(doc.get("products") != null && doc.get("products").ntype == JSON_ARRAY,
          "products is an array");
    check(doc.get_array("products").size() == 3, "products size 3");
    check_str(doc, "products.0.name", "Hammer");
    check_str(doc, "products.2.color", "gray");
    check_int(doc, "products.2.sku", 284758393);
    check(doc.get_object("products.1") != null &&
          doc.get_object("products.1").size() == 0, "products.1 is empty object");

    // --- integers ---------------------------------------------------------------
    check_int(doc, "integers.answer", 42);
    check_int(doc, "integers.minus", -17);
    check_int(doc, "integers.zero", 0);
    check_int(doc, "integers.big", 1000000);
    check_int(doc, "integers.max_longint", 64'sh7FFF_FFFF_FFFF_FFFF);
    check_int(doc, "integers.min_longint", 64'sh8000_0000_0000_0000);
    // 2^63 does not fit in a longint: get_longint must return the default,
    // but the value survives as double and in the raw text
    check(doc.get_longint("integers.too_big", -1) == -1,
          "too_big overflows longint -> default");
    check(doc.get_real("integers.too_big") > 9.2e18,
          "too_big still readable as real");
    check_str(doc, "integers.too_big", "<MISSING>");  // number, not string

    // --- floats -------------------------------------------------------------------
    check_real(doc, "floats.pi", 3.1415);
    check_real(doc, "floats.million", 1.0e6);
    check_real(doc, "floats.neg_exp", 5.0e-3);
    check_real(doc, "floats.exp_plus", 150.0);
    check_real(doc, "floats.neg_zero", 0.0);
    check(doc.get_longint("floats.million", -1) == -1,
          "1e6 is not an integer literal -> get_longint default");
    // integers are readable as reals
    check_real(doc, "integers.answer", 42.0);

    // --- strings ---------------------------------------------------------------------
    check_str(doc, "strings.basic", "I'm a string. \"You can quote me\".");
    s = doc.get_string("strings.unicode");
    check(s.len() == 5 && s.getc(3) == 8'hC3 && s.getc(4) == 8'hA9,
          "unicode is UTF-8 encoded (caf + U+00E9)");
    check(doc.get_string("strings.unicode_esc") == doc.get_string("strings.unicode"),
          "\\u00e9 escape equals literal U+00E9");
    check_str(doc, "strings.escapes", {ch(8), ch(12), ch(10), ch(13), ch(9),
                                       "/", "\\", "\""});
    s = doc.get_string("strings.pair_esc");
    check(s.len() == 4 && s.getc(0) == 8'hF0 && s.getc(1) == 8'h9F &&
          s.getc(2) == 8'h98 && s.getc(3) == 8'h80,
          "\\uD83D\\uDE00 surrogate pair -> U+1F600 (UTF-8 F0 9F 98 80)");
    check(doc.get_string("strings.pair") == s,
          "literal emoji equals surrogate-pair escape");
    s = doc.get_string("strings.nul");
    check(s.len() == 3 && (s.getc(1) & 8'hFF) == CH_NULMARK,
          "escaped NUL uses the NUL marker byte");
    check_str(doc, "strings.empty", "");

    // --- duplicate keys: last wins ----------------------------------------------
    check_str(doc, "dup.key", "last");

    // --- serialization round-trip -------------------------------------------------
    begin
      json_doc doc2;
      string compact;
      compact = doc.to_json();
      check(compact.len() > 0 && compact.getc(0) == "{",
            "to_json produces an object");
      doc2 = json_doc::parse_string(compact);
      check(doc2.ok, "compact re-serialization parses");
      check(doc2.get_longint("database.connection_max", -1) == 5000,
            "round-trip preserves values");
      check(doc2.get_string("strings.pair_esc") ==
            doc.get_string("strings.pair_esc"),
            "round-trip preserves surrogate-pair strings");
      // raw number text is preserved exactly
      check(doc.to_json() == doc2.to_json(),
            "double round-trip is stable");
    end

    // --- write_file: serialize the document to a file ------------------------------
    // (the testbench runs with cwd=build/, so relative paths land there)
    begin
      json_doc doc3;
      int nerrs;
      check(doc.write_file("api_write_pretty.json"),
            "write_file (pretty) succeeds");
      check(doc.write_file("api_write_compact.json", 0),
            "write_file (compact) succeeds");
      doc3 = json_doc::parse_file("api_write_pretty.json");
      check(doc3.ok, "pretty file re-parses");
      check(doc3.to_json() == doc.to_json(),
            "pretty file round-trip is stable");
      doc3 = json_doc::parse_file("api_write_compact.json");
      check(doc3.ok, "compact file re-parses");
      check(doc3.to_json() == doc.to_json(),
            "compact file round-trip is stable");
      nerrs = doc.errors.size();
      check(!doc.write_file("/no/such/dir/out.json"),
            "write_file to a bad path returns 0");
      check(doc.errors.size() == nerrs + 1 &&
            doc.errors[nerrs].len() > 0,
            "failed write_file records an error message");
    end

    // --- object key order ---------------------------------------------------------
    o = doc.get_object("database");
    check(o != null && o.keys.size() == 6 && o.keys[0] == "enabled" &&
          o.keys[5] == "fallback",
          "object preserves document key order");

    // --- negative tests: these files must FAIL to parse ---------------------------
    if (!$test$plusargs("SKIP_NEG")) begin
      $display("== negative tests ==");
      expect_parse_error({testdir, "/invalid_trailing_comma.json"});
      expect_parse_error({testdir, "/invalid_leading_zero.json"});
      expect_parse_error({testdir, "/invalid_escape.json"});
      expect_parse_error({testdir, "/invalid_unterminated.json"});
      expect_parse_error({testdir, "/invalid_trailing.json"});
      expect_parse_error({testdir, "/invalid_ctrl_char.json"});
      expect_parse_error({testdir, "/invalid_unclosed.json"});
      expect_parse_error({testdir, "/invalid_plus.json"});
      expect_parse_error({testdir, "/invalid_lone_surrogate.json"});
    end

    // --- summary --------------------------------------------------------------------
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
