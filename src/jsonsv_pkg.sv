// ---------------------------------------------------------------------------
// jsonsv_pkg.sv : pure-SystemVerilog JSON parser package (RFC 8259)
//
// Usage:
//   import jsonsv_pkg::*;
//   json_doc doc = json_doc::parse_file("config.json");
//   if (!doc.ok) foreach (doc.errors[i]) $display("%s", doc.errors[i]);
// ---------------------------------------------------------------------------

package jsonsv_pkg;

  `include "jsonsv_types.sv"
  `include "jsonsv_dom.sv"
  `include "jsonsv_lexer.sv"
  `include "jsonsv_parser.sv"
  `include "jsonsv_enc.sv"
  `include "jsonsv_doc.sv"
  `include "jsonsv_ref.sv"

endpackage
