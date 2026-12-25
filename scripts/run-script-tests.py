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
number found, so a test can't go missing unnoticed.
"""

import argparse
import concurrent.futures
import io
import sys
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


def run(ids, directory):
    """One group in this process: (tests run, skipped, passed, output, seconds)."""
    if directory not in sys.path:
        sys.path.insert(0, directory)
    output = io.StringIO()
    started = time.monotonic()
    suite = unittest.defaultTestLoader.loadTestsFromNames(ids)
    result = unittest.TextTestRunner(stream=output, verbosity=2).run(suite)
    return result.testsRun, len(result.skipped), result.wasSuccessful(), output.getvalue(), time.monotonic() - started


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--jobs", type=int, default=8)
    parser.add_argument("--directory", default=str(TESTS))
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
    with concurrent.futures.ProcessPoolExecutor(max_workers=options.jobs) as pool:
        running = {pool.submit(run, ids, options.directory): ids for ids in groups(tests)}
        for done in concurrent.futures.as_completed(running):
            ids = running[done]
            try:
                count, skips, passed, output, seconds = done.result()
            except Exception as error:  # noqa: BLE001 - a process that died is a failure, whatever the reason
                count, skips, passed, output, seconds = 0, 0, False, f"{ids}: {error!r}\n", 0
            ran += count
            skipped += skips
            slowest.append((seconds, ids[0]))
            print(output, end="", flush=True)
            if not passed:
                failed.append((ids, output))

    if failed:
        print(f"\n{'=' * 70}\n{len(failed)} group(s) of tests failed, again without the rest:")
        for _, output in failed:
            print(output)
    for seconds, name in sorted(slowest, reverse=True)[:3]:
        print(f"slowest: {seconds:5.1f} s  {name}")
    print(f"ran {ran} of {len(tests)} tests ({skipped} skipped) in {time.monotonic() - started:.1f} s, "
          f"{len(failed)} group(s) failed")
    return 1 if failed or ran != len(tests) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
