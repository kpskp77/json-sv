# jsonsv — Pure SystemVerilog JSON Parser + Builder

An RFC 8259 JSON parser and writer written in pure SystemVerilog (no DPI, no
external dependencies). It builds an in-memory DOM with typed accessors, a
dotted-path builder for generating documents from scratch, node-level getters
and setters that read and edit any subtree in place, and a serializer,
intended for configuration loading/generation in testbenches and EDA flows.

Tested with Synopsys VCS O-2018.09; should also work with Questa/Xcelium.

## Layout

```
src/
  jsonsv_pkg.sv      package + include list (compile this one file)
  jsonsv_types.sv    enums, char helpers, input validation (UTF-8/NUL), json_err
  jsonsv_dom.sv      json_node (reads + writes) / json_value / json_array /
                     json_object
  jsonsv_lexer.sv    character cursor over the source text
  jsonsv_parser.sv   recursive-descent parser (collects errors)
  jsonsv_enc.sv      JSON serializer (compact + pretty)
  jsonsv_doc.sv      json_doc: entry points, document-level path accessors,
                     dump()
scripts/
  run_json_test.py   drives JSONTestSuite (sharded, batch mode)
tests/
  tb_jsontest.sv     suite runner: parses one file or a batch list and
                     emits compact JSON (single file) / INVALID (parse error)
  tb_api.sv          self-checking API testbench: accessors, escapes,
                     round-trip serialization, error messages
  tb_build.sv        self-checking builder testbench: create/set/append/remove,
                     subtree handles, array padding, key order,
                     error handling, round-trip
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

// any existing node carries the same getters and setters, so a subtree can be
// read and edited with paths relative to it (see "Node-level" below)
json_node srv = doc.at("server");
if (srv != null) begin
  longint p = srv.get_longint("port", 8080);   // same as doc.get_longint("server.port")
  void'(srv.set_string("host", "localhost")); // same as doc.set_string("server.host", ...)
end
```

### Building a document (writer)

```systemverilog
json_doc d = json_doc::create();                // root = {} (or create(JSON_ARRAY))

// dotted paths; missing intermediate objects/arrays are created on the way down
void'(d.set_string ("server.host", "localhost"));
void'(d.set_longint("server.port", 8080));
void'(d.set_bool   ("server.enabled", 1));
void'(d.set_real   ("limits.ratio", 0.1));      // 0.1, not 0.10000000000000001
void'(d.set_null   ("server.fallback"));
void'(d.set_array  ("server.tags"));            // explicit empty container
void'(d.set_object ("extra"));

// arrays: all-digit segment = index (gaps padded with nulls), '-' = append
void'(d.set_string     ("database.ports.0", "primary"));
void'(d.append_string  ("server.tags", "prod"));
void'(d.append_longint ("server.tags", 7));
void'(d.append_object  ("plugins"));            // plugins: [ {} ]

// remove a key or an array element
void'(d.remove("server.fallback"));
void'(d.remove("database.ports.0"));

if (!d.ok) foreach (d.errors[i]) $display("BUILD ERROR: %s", d.errors[i]);

string text = d.to_json();
string pretty = d.to_json_pretty();
void'(d.write_file("generated.json"));          // pretty
void'(d.write_file("generated.min.json", 0));   // compact

// adopt an existing DOM / replace the whole root
json_object so = new();
so.put("a", json_value::mk_int(7));
void'(d.set_node("manual", so));
void'(d.set_node("", json_value::mk_string("new root")));
```

Every builder call returns 1 on success. On failure it returns 0, appends a
message to `errors`, and clears `ok`; `d.clear_errors()` restores `ok` once the
document is structurally sound again. Handy scalar factories are available on
`json_value` (`mk_null`, `mk_bool`, `mk_int`, `mk_real`, `mk_string`,
`mk_number`) for building subtrees directly.

### Node-level reads and writes (json_node)

`doc.at(path)` returns a `json_node` — the node already in the DOM, not a
wrapper. `json_node` carries the whole read *and* write API, so every path
below a node is relative to it and a subtree can be inspected and edited
without repeating its prefix. `doc.get(path)` does the same lookup but returns
null instead of recording an error. Failures are recorded on the owning
document (`doc.errors` / `doc.ok`), with the path shown relative to the node
the call was made on.

Starting from `config.json`:

```json
{
  "server": { "host": "example.com", "port": 8080, "tags": ["prod"] },
  "debug": false
}
```

```systemverilog
json_doc doc = json_doc::parse_file("config.json");
json_node srv = doc.at("server");           // the node, null if not found

longint port = srv.get_longint("port", 0);  // relative read -> 8080
bit has_tls  = srv.exists("tls");           // false

void'(srv.set_string ("host", "localhost")); // server.host
void'(srv.set_longint("tls.port", 443));    // server.tls.port (tls auto-created)
void'(srv.append_string("tags", "edge"));   // server.tags -> ["prod", "edge"]
void'(srv.remove("port"));                   // relative remove

json_node tls  = srv.at("tls");               // nested node
json_node tags = doc.at("server.tags");       // the array itself
void'(tags.append_string("", "canary"));     // "" = the node itself (the array)
int n = tags.size();                         // 3
```

Result (`doc.to_json_pretty()`, `tags.to_json()` is `["prod","edge","canary"]`):

```json
{
  "server": {
    "host": "localhost",
    "tags": [
      "prod",
      "edge",
      "canary"
    ],
    "tls": {
      "port": 443
    }
  },
  "debug": false
}
```

What a node exposes (all paths relative to the node):

| Group | Members |
|---|---|
| reads | `get`, `get_string`, `get_longint`, `get_int`, `get_real`, `get_bool`, `get_array`, `get_object`, `exists`, `is_null`, `size` |
| raw values | `as_string`, `as_longint`, `as_real`, `as_bool` (virtual, overridden by `json_value`; containers return the default) |
| writes | `set_node`, `set_null`, `set_bool`, `set_string`, `set_longint`, `set_int`, `set_real`, `set_object`, `set_array`, `append` + `append_null/_bool/_string/_longint/_int/_real/_object/_array`, `remove` |
| navigation | `at(child_path)` / `lookup(child_path)` (a sub-node, no error), `child(seg)` (one path segment) |
| output | `to_json`, `to_json_pretty` (this subtree only), `dump` |

Rules and limits:

- `at()` only resolves an existing node; create missing containers first with
  `set_object`/`set_array` (on the document or on a parent node). Calls on a
  null handle are not guarded — test `if (n != null)` first.
- Path syntax, auto-creation of intermediate containers, array indexing/`-`
  appending, the 1000-level depth limit and the error rules are identical to
  `json_doc` (see *Building a document* and *Behavior notes*).
- A node cannot replace or remove itself: `set_node("")` / `remove("")` on a
  node are rejected, because that would change its slot in its parent — use
  the parent node or an absolute `json_doc` path (only `json_doc` may swap its
  own root with `set_node("")`).
- Errors are recorded on the owning document and show the relative path, e.g.
  `path 'host.deep': segment 'host' is a string scalar; ...` — there is no
  extra location tag, so report the node you called into yourself.
- Editing a parsed document is in place: untouched members keep their original
  number text and key order; `clear_errors()` resets `ok` after a failure.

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
  against inputs like 100000 nested arrays); the builder applies the same
  limit to path depth.
- **Builder path syntax** shares the accessor syntax: `.` separates segments,
  all-digit segments address arrays (creating/padding them as needed) and any
  other segment addresses an object member. A key therefore cannot contain a
  `.`; use the DOM classes (`json_object::put`) for such keys. Writing through
  an existing scalar is an error rather than a silent overwrite — replace it
  explicitly with `set_object`/`set_array`/`set_null`/....
- **Node-level writes**: `doc.at(path)` returns the `json_node` itself, which
  applies the same path rules relative to that node, so any subtree can be
  modified without spelling out the full path every time. A node is never
  replaced or removed through its own handle (that would need the parent's
  slot); use the parent node or an absolute `json_doc` path. Writers reach the
  DOM through the node that owns them, so a broken path fails the call and is
  reported in the owning document's `errors`.
- **Built reals** are emitted in the shortest decimal form that reparses to the
  same double; NaN and infinity are rejected because JSON cannot represent
  them. Array indexes above 100000 are refused so a mistyped path cannot
  allocate an unbounded array of nulls.
- **Escaped ``**: SV strings cannot hold a NUL byte (`$sformatf("%c",0)`
  yields a space), so it is stored as marker byte `0xFF` (never valid in
  UTF-8) and re-encoded as `` on serialization.

## Testing

```
git submodule update --init --recursive   # fetch JSONTestSuite
just api        # self-checking API testbench
just builder    # self-checking builder testbench
just jsontest   # JSONTestSuite: y_ must parse, n_ must fail
just check      # all of the above
```

`just jsontest` additionally compares the re-serialized output of every
`y_*.json` file semantically against Python's own parse of the input, so it
checks not only acceptance but also parse correctness.
`i_*.json` (implementation-defined) files are run and reported but never
counted as failures.

## License

MIT, see [LICENSE](LICENSE).
