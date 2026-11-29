// ---------------------------------------------------------------------------
// tb_jsontest.sv : JSONTestSuite-compatible runner
//
// Single file mode:
//   +JSON=<path>   file to parse (required)
//   +OUT=<path>    write re-serialized JSON here (default: stdout)
//
// Batch mode (amortizes simulator start-up over many files):
//   +LIST=<path>   file with one "<input>\t<output>" pair per line
//                  (blank lines ignored). For every entry the compact
//                  re-serialized JSON is written to <output>, or "INVALID"
//                  when parsing failed.
//
// A parse failure never aborts the batch; the runner reports how many files
// were read and how many parsed, and the driver script inspects the output
// files. (VCS exits 0 even after $fatal, so files are the only reliable
// channel.)
// ---------------------------------------------------------------------------
module tb_jsontest;
  import jsonsv_pkg::*;

  localparam byte CH_LF  = 8'd10;
  localparam byte CH_TAB = 8'd9;

  // read a whole text file into a string ("" when it cannot be opened)
  function automatic string slurp(string path);
    int fd;
    byte unsigned fbuf[8192];
    int n;
    string s = "";
    fd = $fopen(path, "rb");
    if (fd == 0) return "";
    while (!$feof(fd)) begin
      n = $fread(fbuf, fd);
      for (int i = 0; i < n; i++)
        s = {s, ch(fbuf[i])};
    end
    $fclose(fd);
    return s;
  endfunction

  // parse one document; returns 1 when it parsed. <out> may be "" (stdout).
  function automatic int one(string in_path, string out_path);
    json_doc doc;
    int fd = 0;
    doc = json_doc::parse_file(in_path);
    if (out_path != "") begin
      fd = $fopen(out_path, "w");
      if (fd == 0) begin
        $display("FATAL: cannot open %s", out_path);
        $finish;
      end
    end
    if (!doc.ok) begin
      foreach (doc.errors[i])
        $display("PARSE ERROR %s: %s", in_path, doc.errors[i]);
      if (fd != 0) $fwrite(fd, "INVALID\n");
      if (fd != 0) $fclose(fd);
      return 0;
    end
    if (fd != 0) $fwrite(fd, "%s\n", json_enc::encode(doc.root));
    else $display("%s", json_enc::encode(doc.root));
    if (fd != 0) $fclose(fd);
    return 1;
  endfunction

  initial begin
    string path, out, list;
    bit have_json;

    have_json = $value$plusargs("JSON=%s", path);

    if ($value$plusargs("LIST=%s", list)) begin
      string text, cur, in_s, out_s;
      int nfiles = 0, nok = 0, i, j, tab;
      byte c;
      text = slurp(list);
      if (text == "") begin
        $display("FATAL: cannot read list %s", list);
        $finish;
      end
      cur = "";
      // the extra iteration flushes the last line without a trailing LF
      for (i = 0; i <= text.len(); i++) begin
        c = (i < text.len()) ? text.getc(i) : CH_LF;
        if (c == CH_LF) begin
          if (cur != "") begin
            tab = -1;
            for (j = 0; j < cur.len(); j++)
              if (cur.getc(j) == CH_TAB) begin
                tab = j;
                break;
              end
            if (tab <= 0 || tab == cur.len() - 1) begin
              $display("FATAL: bad list entry '%s'", cur);
              $finish;
            end
            in_s  = cur.substr(0, tab - 1);
            out_s = cur.substr(tab + 1, cur.len() - 1);
            nfiles++;
            nok += one(in_s, out_s);
          end
          cur = "";
        end
        else cur = {cur, ch(c & 8'hFF)};
      end
      $display("BATCH DONE: %0d files, %0d parsed", nfiles, nok);
      $finish;
    end

    if (!have_json) begin
      $display("usage: simv_jsontest +JSON=<file> [+OUT=<json>]");
      $display("       simv_jsontest +LIST=<file>");
      $finish;
    end
    if (!$value$plusargs("OUT=%s", out)) out = "";
    void'(one(path, out));
    $finish;
  end
endmodule
