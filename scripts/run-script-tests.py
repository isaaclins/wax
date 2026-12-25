#!/usr/bin/env python3
"""Runs the script tests in scripts/tests side by side.

    python3 scripts/run-script-tests.py            every test
    python3 scripts/run-script-tests.py --jobs 4   with 4 processes instead of 8

The same tests `python3 -m unittest discover -s scripts/tests` runs. Most of their minute goes into
waiting (a stand-in app that must be given up on, a limit that has to run out), and one after the
other those waits add up. Here every test runs in one of a few processes, on its own. Tests of a
class with a `setUpClass` or a module with a `setUpModule` share something, so they stay together
and in order.

Fails when a test fails, when a process dies, and when the number of tests that ran isn't the
number found, so a test can't go missing unnoticed. When a test hangs or takes its process down,
the last lines name the tests that were running.
"""

import argparse
import concurrent.futures
import concurrent.futures.process
import io
import multiprocessing
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path

TESTS = Path(__file__).resolve().parent / "tests"


def cases(suite):
    for test in suite:
        if isinstance(test, unittest.TestSuite):
            yield from cases(test)
        else:
            yield test


def groups(tests):
    """Lists of test ids that have to run together, in the order they were found."""
    found = {}
    for test in tests:
        cls = type(test)
        module = sys.modules[cls.__module__]
        if hasattr(module, "setUpModule") or hasattr(module, "tearDownModule"):
            key = cls.__module__
        elif "setUpClass" in vars(cls) or "tearDownClass" in vars(cls) or any(
            name in vars(base)
            for base in cls.__mro__[1:]
            if base is not unittest.TestCase and base is not object
            for name in ("setUpClass", "tearDownClass")
        ):
            key = f"{cls.__module__}.{cls.__qualname__}"
        else:
            key = test.id()
        found.setdefault(key, []).append(test.id())
    return list(found.values())


def run(ids, directory, busy):
    """One group in this process: (tests run, skipped, passed, output, seconds). While it runs, a file in `busy` names it."""
    note = Path(busy) / str(os.getpid())
    note.write_text("\n".join(ids))
    if directory not in sys.path:
        sys.path.insert(0, directory)
    output = io.StringIO()
    started = time.monotonic()
    suite = unittest.defaultTestLoader.loadTestsFromNames(ids)
    result = unittest.TextTestRunner(stream=output, verbosity=2).run(suite)
    note.unlink()
    return result.testsRun, len(result.skipped), result.wasSuccessful(), output.getvalue(), time.monotonic() - started, ids


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--jobs", type=int, default=8)
    parser.add_argument("--directory", default=str(TESTS))
    parser.add_argument("--limit", type=float, default=480, help="give up after this many seconds")
    options = parser.parse_args(argv)

    started = time.monotonic()
    loader = unittest.defaultTestLoader
    tests = list(cases(loader.discover(options.directory)))
    if loader.errors:
        print("\n".join(loader.errors))
        print("a test file doesn't load")
        return 1
    if not tests:
        print(f"no tests in {options.directory}")
        return 1

    ran = skipped = 0
    failed = []
    slowest = []
    with tempfile.TemporaryDirectory() as busy, concurrent.futures.ProcessPoolExecutor(max_workers=options.jobs) as pool:
        running = [pool.submit(run, ids, options.directory, busy) for ids in groups(tests)]
        try:
            for done in concurrent.futures.as_completed(running, timeout=options.limit):
                count, skips, passed, output, seconds, ids = done.result()
                ran += count
                skipped += skips
                slowest.append((seconds, ids[0]))
                print(output, end="", flush=True)
                if not passed:
                    failed.append(output)
        except (concurrent.futures.TimeoutError, concurrent.futures.process.BrokenProcessPool) as error:
            what = "a test process died" if isinstance(error, concurrent.futures.process.BrokenProcessPool) \
                else f"not done after {options.limit:.0f} s"
            names = "\n".join(note.read_text() for note in sorted(Path(busy).iterdir()))
            failed.append(f"{what}. Running at that moment:\n{names}\n")
            for process in multiprocessing.active_children():
                process.kill()

    if failed:
        print(f"\n{'=' * 70}\n{len(failed)} group(s) of tests failed, again without the rest:")
        for output in failed:
            print(output)
    for seconds, name in sorted(slowest, reverse=True)[:3]:
        print(f"slowest: {seconds:5.1f} s  {name}")
    print(f"ran {ran} of {len(tests)} tests ({skipped} skipped) in {time.monotonic() - started:.1f} s, "
          f"{len(failed)} group(s) failed")
    return 1 if failed or ran != len(tests) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
