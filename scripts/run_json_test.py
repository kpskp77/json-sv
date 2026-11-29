#!/usr/bin/env python3
"""Run the JSONTestSuite conformance suite against the jsonsv parser.

Usage:
    run_json_test.py --simv build/simv_jsontest [--suite tests/JSONTestSuite]
                     [--jobs N] [--verbose] [--filter SUBSTR]

The suite (https://github.com/nst/JSONTestSuite, a git submodule) classifies
every file in test_parsing/ by prefix:

  y_*.json  must parse; the re-serialized JSON the simulator emits is also
            compared semantically against Python's own parse of the input
            (numbers compared by float value, so huge integers/exponents
            that exceed 64-bit precision still match)
  n_*.json  must FAIL to parse
  i_*.json  implementation-defined; outcome is reported but never fails

The suite is sharded across N simulator processes (default: number of CPUs,
capped at 8). Each shard parses its files in one simulator run (+LIST=), so
start-up cost is paid N times instead of once per file.
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def load_json(text):
    """Parse JSON with every number as float (semantic comparison)."""
    return json.loads(text, parse_int=float, parse_float=float)


def shard(entries, n):
    """Split <entries> into n round-robin shards (mixes y_/n_/i_ files)."""
    return [entries[i::n] for i in range(n) if entries[i::n]]


def run_shard(simv, cases, jobs_dir, idx, chunk, timeout):
    """Parse one shard in a single simulator run; returns a list of failures.

    <chunk> holds suite-relative names (e.g. 'test_parsing/y_object.json')."""
    run_dir = jobs_dir / f"shard{idx}"
    run_dir.mkdir()
    lst = run_dir / "files.lst"
    lines, outputs = [], {}
    for j, entry in enumerate(chunk):
        out = run_dir / f"{j:04d}.json"
        outputs[entry] = out
        lines.append(f"{cases / entry}\t{out}")
    lst.write_text("\n".join(lines) + "\n")

    log = run_dir / "sim.log"
    with open(log, "w") as lf:
        # VCS ships simv as a shim that execs ./<simv>.bin, i.e. it must be
        # started from the directory that holds the compiled binary; all
        # paths handed to it are absolute.
        proc = subprocess.Popen(
            [str(simv), f"+LIST={lst}"],
            cwd=simv.parent, stdout=lf, stderr=subprocess.STDOUT, text=True)
        try:
            proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise RuntimeError(f"shard {idx} timed out after {timeout}s "
                               f"(log: {log})")

    fails = []
    for entry in chunk:
        name = Path(entry).name
        out = outputs[entry]
        text = out.read_text(errors="replace") if out.exists() else ""
        parsed = bool(text) and not text.startswith("INVALID")
        detail = ""
        if name.startswith("y_"):
            if not parsed:
                detail = "expected valid, parser rejected" + (
                    f" (no output, see {log})" if not text else "")
            else:
                try:
                    got = load_json(text)
                    exp = load_json(
                        (cases / entry).read_text(errors="replace"))
                    if got != exp:
                        detail = (f"JSON mismatch:\n  exp={exp!r}\n"
                                  f"  got={got!r}")[:400]
                except Exception as e:
                    detail = f"compare error: {e}"
        elif name.startswith("n_"):
            if parsed:
                detail = "expected invalid, parser accepted"
        # i_*: implementation-defined, never fails
        if detail:
            fails.append((entry, detail))
    return fails


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--simv", required=True)
    ap.add_argument("--suite", default="tests/JSONTestSuite",
                    help="JSONTestSuite checkout (git submodule)")
    ap.add_argument("--dir", default="test_parsing",
                    help="case directory inside the suite")
    ap.add_argument("--jobs", "-j", type=int, default=0,
                    help="simulator processes (0 = min(cpu_count, 8))")
    ap.add_argument("--timeout", type=int, default=900,
                    help="per-shard timeout in seconds")
    ap.add_argument("--verbose", "-v", action="store_true")
    ap.add_argument("--filter", default="")
    ap.add_argument("--keep", action="store_true",
                    help="keep the per-shard output directory")
    ap.add_argument("--workdir", default="build",
                    help="temp dir root; must be visible to the simulator "
                         "(VCS container mounts, default build)")
    args = ap.parse_args()

    suite = Path(args.suite).resolve()
    cases = suite
    simv = Path(args.simv).resolve()
    case_dir = suite / args.dir
    if not case_dir.is_dir():
        sys.exit(f"missing {case_dir} -- run: "
                 f"git submodule update --init --recursive")
    entries = sorted(
        f"{args.dir}/{p.name}" for p in case_dir.glob("*.json"))
    if args.filter:
        entries = [e for e in entries if args.filter in e]
    if not entries:
        print("no test files selected")
        sys.exit(1)

    jobs = args.jobs or min(os.cpu_count() or 1, 8)
    jobs = max(1, min(jobs, len(entries)))

    chunks = shard(entries, jobs)
    t0 = time.time()
    tmp = tempfile.TemporaryDirectory(dir=args.workdir, suffix=".jsonrun")
    jobs_dir = Path(tmp.name)
    failed, done = [], 0
    try:
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            futures = [(len(c), pool.submit(run_shard, simv, cases, jobs_dir,
                                            i, c, args.timeout))
                       for i, c in enumerate(chunks)]
            for size, fut in futures:
                failed.extend(fut.result())
                done += size
                print(f"  ... {done}/{len(entries)} "
                      f"({done - len(failed)} ok so far, "
                      f"{len(failed)} failed)", flush=True)
    finally:
        if args.keep:
            print(f"per-shard outputs kept in {jobs_dir}")
            tmp._finalizer.detach()
        else:
            tmp.cleanup()

    passed = len(entries) - len(failed)
    dt = time.time() - t0
    print(f"\nJSONTestSuite [{args.dir}]: {passed}/{len(entries)} passed, "
          f"{len(failed)} failed  ({dt:.1f}s, {jobs} jobs)")
    if failed:
        failed.sort()
        for entry, detail in (failed if args.verbose else failed[:20]):
            print(f"  FAIL {entry}: {detail.splitlines()[0]}")
        if len(failed) > 20 and not args.verbose:
            print(f"  ... and {len(failed)-20} more (use --verbose)")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
