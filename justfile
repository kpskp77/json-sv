# jsonsv -- pure-SystemVerilog JSON parser
#
#   just                      conformance suite (= just jsontest)
#   just --list               list recipes
#   just jsontest             JSONTestSuite (nst/JSONTestSuite, test_parsing)
#   just jsontest test_parsing 8     (case dir, number of simulator jobs)
#   just api                  self-checking API testbench (accessors/dump/enc)
#   just builder              self-checking builder testbench (create/set/append/remove)
#   just api tests/api/example.json  parse a different document
#   just check                jsontest + api + builder
#   just parse tests/my.json  re-serialize one file (compact JSON)
#   just clean
#
# The conformance suite lives in tests/JSONTestSuite, a git submodule:
#   git submodule update --init --recursive
#
# All build/run artifacts go into build/ (git-ignored).

set shell := ["bash", "-uc"]

build_dir := "build"

srcs := "src/jsonsv_types.sv src/jsonsv_dom.sv src/jsonsv_lexer.sv src/jsonsv_parser.sv src/jsonsv_enc.sv src/jsonsv_doc.sv src/jsonsv_ref.sv src/jsonsv_pkg.sv"
tb_jsontest := "tests/tb_jsontest.sv"
tb_api      := "tests/tb_api.sv"
tb_build    := "tests/tb_build.sv"

suite     := env("JSONTEST_SUITE", "tests/JSONTestSuite")
case_dir  := env("JSONTEST_DIR", "test_parsing")
default_jobs := env("JSONTEST_JOBS", "8")

api_json := env("JSON", "tests/api/example.json")
api_dir  := "tests/api"

# run the conformance suite
default: jsontest

# ---------------------------------------------------------------------------
# build
# ---------------------------------------------------------------------------

# compile a testbench into build/<out> (recompiles only when sources changed)
[private]
_build out tbfile:
    #!/usr/bin/env bash
    set -euo pipefail
    bin="{{build_dir}}/{{out}}"
    deps=({{srcs}} {{tbfile}})
    if [ -x "$bin" ]; then
        stale=$(find "${deps[@]}" -newer "$bin" -print -quit)
        if [ -z "$stale" ]; then
            echo "up to date: $bin"
            exit 0
        fi
    fi
    mkdir -p "{{build_dir}}"
    # run from build/ so the launcher script and the .daidir sit together
    cd "{{build_dir}}"
    vcs -full64 -sverilog -timescale=1ns/1ps +incdir+../src \
        ../src/jsonsv_pkg.sv ../{{tbfile}} -o {{out}} \
        -l compile_{{out}}.log
    # warnings are not allowed: fail the build if the compile log has any
    if grep -qE '^(Warning|Error)-' compile_{{out}}.log; then
        echo "compile warnings/errors are not allowed (see {{build_dir}}/compile_{{out}}.log):" >&2
        grep -E '^(Warning|Error)-' compile_{{out}}.log >&2
        rm -f {{out}}
        exit 1
    fi

# ---------------------------------------------------------------------------
# tests
# ---------------------------------------------------------------------------

# build the JSONTestSuite runner
simv_jsontest: (_build "simv_jsontest" tb_jsontest)

# build the API testbench
simv_api: (_build "simv_api" tb_api)

# build the builder testbench
simv_build: (_build "simv_build" tb_build)

# run the JSONTestSuite conformance suite (y_ must parse, n_ must fail)
jsontest dir=case_dir jobs=default_jobs: simv_jsontest
    #!/usr/bin/env bash
    set -euo pipefail
    if [ ! -d "{{suite}}/{{dir}}" ]; then
        echo "missing {{suite}}/{{dir}} -- fetch the submodule first:" >&2
        echo "  git submodule update --init --recursive" >&2
        exit 1
    fi
    python3 scripts/run_json_test.py \
        --simv {{build_dir}}/simv_jsontest \
        --suite {{suite}} \
        --dir {{dir}} \
        --jobs {{jobs}}

# self-checking API testbench: accessors, serialization, dump(), error text
api file=api_json: simv_api
    cd {{build_dir}} && ./simv_api \
        +JSON={{absolute_path(file)}} \
        +TESTDIR={{absolute_path(api_dir)}} -l api.log

# self-checking builder testbench: create/set/append/remove, error handling
builder: simv_build
    cd {{build_dir}} && ./simv_build -l build.log

# re-serialize one document as compact JSON (debugging aid)
parse file: simv_jsontest
    cd {{build_dir}} && ./simv_jsontest +JSON={{absolute_path(file)}}

# conformance suite + API + builder testbenches
check: jsontest api builder

# remove all build artifacts
clean:
    rm -rf {{build_dir}}
