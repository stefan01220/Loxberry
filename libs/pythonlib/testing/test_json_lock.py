#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_json_lock.py - Offline test of LoxBerryJSON with lockexclusive: changes of
several processes to the same file must not get lost.

Usage: python3 libs/pythonlib/testing/test_json_lock.py
"""

import fcntl
import os
import resource
import shutil
import subprocess
import sys
import tempfile
import time

LIBDIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, LIBDIR)

from loxberry.json import LoxBerryJSON

TMP = tempfile.mkdtemp(prefix="lbjsonlock_")
FILE = TMP + "/test.json"
failures = 0


def check(name, got, expected):
    global failures
    if got == expected:
        print("ok   %s" % name)
    else:
        failures += 1
        print("FAIL %s: expected %r, got %r" % (name, expected, got))


def put(text):
    with open(FILE, "w", encoding="utf-8") as fh:
        fh.write(text)


def get():
    with open(FILE, encoding="utf-8") as fh:
        return fh.read()


def is_locked():
    with open(FILE, encoding="utf-8") as fh:
        try:
            fcntl.flock(fh, fcntl.LOCK_SH | fcntl.LOCK_NB)
            return False
        except OSError:
            return True


# Several processes count in the same file, which does not exist at the start
WORKER = """
import sys
from loxberry.json import LoxBerryJSON
for i in range(50):
    with LoxBerryJSON() as j:
        cfg = j.open(filename=sys.argv[1], lockexclusive=True)
        cfg["n"] = cfg.get("n", 0) + 1
        j.write()
"""
workers = [subprocess.Popen([sys.executable, "-c", WORKER, FILE],
                            env=dict(os.environ, PYTHONPATH=LIBDIR)) for _ in range(6)]
codes = [w.wait(timeout=60) for w in workers]
check("6 processes: exit codes", codes, [0] * 6)
check("6 processes count to 300", LoxBerryJSON().open(filename=FILE, readonly=True).get("n"), 300)

# How long the lock is kept
put('{"a": "a long value"}')
j = LoxBerryJSON()
cfg = j.open(filename=FILE, lockexclusive=True)
check("locked after open", is_locked(), True)
cfg["a"] = 1
check("write", j.write(), 1)
check("file is written and shortened", get(), '{\n   "a": 1\n}\n')
check("still locked after write", is_locked(), True)
check("write without a change", j.write(), None)
cfg["a"] = 2
check("second write", j.write(), 1)
j.close()
check("free after close", is_locked(), False)
check("second value is written", get(), '{\n   "a": 2\n}\n')

j = LoxBerryJSON()
j.open(filename=FILE, lockexclusive=True)
del j
check("free when the object is gone", is_locked(), False)

with LoxBerryJSON() as j:
    j.open(filename=FILE, lockexclusive=True, writeonclose=True)["a"] = 3
check("free after the with block", is_locked(), False)
check("writeonclose has written", get(), '{\n   "a": 3\n}\n')

j = LoxBerryJSON()
j.open(filename=FILE)
check("not locked without lockexclusive", is_locked(), False)

# Somebody else has the lock
holder = open(FILE, encoding="utf-8")
fcntl.flock(holder, fcntl.LOCK_EX)
start = time.monotonic()
j = LoxBerryJSON()
check("open gives up after locktimeout",
      j.open(filename=FILE, lockexclusive=True, locktimeout=0.3), None)
check("open waited for locktimeout", 0.2 < time.monotonic() - start < 5, True)
check("nothing is written after that", j.write(), None)
holder.close()
check("file is unchanged", get(), '{\n   "a": 3\n}\n')

# Disk full (here: a limit for the file size): no exception, and no lock is left
limit = resource.getrlimit(resource.RLIMIT_FSIZE)
resource.setrlimit(resource.RLIMIT_FSIZE, (10, limit[1]))
try:
    with LoxBerryJSON() as j:
        j.open(filename=FILE, lockexclusive=True)["a"] = "x" * 100
        result = j.write()
except OSError as exc:
    result = exc
resource.setrlimit(resource.RLIMIT_FSIZE, limit)
check("disk full: write returns None", result, None)
check("disk full: not locked afterwards", is_locked(), False)

# Damaged file: exception as before, and no lock is left
put("{damaged")
j = LoxBerryJSON()
try:
    j.open(filename=FILE, lockexclusive=True)
    check("damaged file", "no exception", "ValueError")
except ValueError:
    check("damaged file", "ValueError", "ValueError")
check("damaged file is not locked", is_locked(), False)
check("damaged file is not overwritten", (j.write(), get()), (None, "{damaged"))

shutil.rmtree(TMP, ignore_errors=True)
print("\n%s" % ("%d check(s) failed" % failures if failures else "All checks passed"))
sys.exit(1 if failures else 0)
