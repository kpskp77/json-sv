# jsonsv — Pure SystemVerilog JSON Parser

An RFC 8259 JSON parser written in pure SystemVerilog (no DPI, no external
dependencies). It builds an in-memory DOM with typed accessors, intended for
configuration loading in testbenches and EDA flows.

Tested with Synopsys VCS O-2018.09; should also work with Questa/Xcelium.

## Layout

```
src/
  jsonsv_pkg.sv      package + include list (compile this one file)
  jsonsv_types.sv    enums, char helpers, input validation (UTF-8/NUL)
  jsonsv_dom.sv      json_node / json_value / json_array / json_object
  jsonsv_lexer.sv    character cursor over the source text
  jsonsv_parser.sv   recursive-descent parser (collects errors)
  jsonsv_enc.sv      JSON serializer (compact + pretty)
  jsonsv_doc.sv      json_doc: entry points, path accessors, dump()
scripts/
  run_json_test.py   drives JSONTestSuite (sharded, batch mode)
tests/
  tb_jsontest.sv     suite runner: parses one file or a batch list and
                     emits compact JSON (single file) / INVALID (parse error)
  tb_api.sv          self-checking API testbench: accessors, escapes,
                     round-trip serialization, error messages
  api/               fixtures for the API testbench (example.json + 9 invalid)
  JSONTestSuite/     git submodule: https://github.com/nst/JSONTestSuite
justfile             build/test recipes (just)
```

## Usage

```systemverilog
import jsonsv_pkg::*;

json_doc doc = json_doc::parse_file("config.json");
if (!doc.ok) begin
  foreach (doc.errors[i]) $display("PARSE ERROR: %s", doc.errors[i]);
  $fatal(1);
end

string  name  = doc.get_string("server.host", "localhost");  // with default
longint port  = doc.get_longint("server.port", 8080);
real    ratio = doc.get_real("limits.ratio", 1.0);           // int coerced to real
bit     dbg   = doc.get_bool("debug", 0);
bit     none  = doc.is_null("server.fallback");

// arrays: numeric path segments index into arrays
longint p0 = doc.get_longint("database.ports.0", -1);

// raw node access
json_array ports = doc.get_array("database.ports");
foreach (ports.items[i]) $display("%s", ports.items[i].to_string());

// serialization
string compact = doc.to_json();          // exact number round-trip
string pretty  = doc.to_json_pretty();
void'(doc.write_file("out.json"));       // pretty, to a file
void'(doc.write_file("out.min.json", 0)); // compact, to a file

doc.dump();  // pretty-print the whole DOM
```

## Behavior notes

- **Strict RFC 8259 grammar**: any top-level value (not just object/array),
  no comments, no trailing commas, no single quotes, no leading `+` or
  leading zeros in numbers, `true`/`false`/`null` lowercase only.
- **UTF-8 validated** before parsing (RFC 8259 §8.1); one leading UTF-8 BOM
  is tolerated and skipped; raw NUL bytes are rejected.
- **Strings**: only the RFC escapes (`\" \\ \/ \b \f \n \r \t \uXXXX`);
  raw control characters (< 0x20) are rejected; `\uXXXX` surrogate pairs
  are combined into one code point, unpaired surrogates are rejected.
- **Numbers keep their source text**, so values outside 64-bit integer or
  double range (e.g. `9223372036854775808`, `1e999`) round-trip exactly.
  `get_longint` returns the default for non-integer or overflowing numbers;
  `get_real` returns a best-effort double.
- **Duplicate object keys**: the last value wins (like most implementations).
- **Nesting depth** is limited to 1000 levels (protects the simulator stack
  against inputs like 100000 nested arrays).
- **Escaped ``**: SV strings cannot hold a NUL byte (`$sformatf("%c",0)`
  yields a space), so it is stored as marker byte `0xFF` (never valid in
  UTF-8) and re-encoded as `` on serialization.

## Testing

```
git submodule update --init --recursive   # fetch JSONTestSuite
just api        # self-checking API testbench
just jsontest   # JSONTestSuite: y_ must parse, n_ must fail
just check      # both
```

`just jsontest` additionally compares the re-serialized output of every
`y_*.json` file semantically against Python's own parse of the input, so it
checks not only acceptance but also parse correctness.
`i_*.json` (implementation-defined) files are run and reported but never
counted as failures.

## License

MIT, see [LICENSE](LICENSE).
