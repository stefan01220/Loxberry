#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_log.py - Offline test of LBLog: logging from several threads, continuing
a session, and a log that cannot be written must not stop the script.

Works in a temporary LBHOMEDIR, no LoxBerry is needed.

Usage: python3 libs/pythonlib/testing/test_log.py
"""

import contextlib
import io
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading

HOME = tempfile.mkdtemp(prefix="lbtestlog_")
os.environ["LBHOMEDIR"] = HOME
DBFILE = HOME + "/log/system_tmpfs/logs_sqlite.dat"
os.makedirs(os.path.dirname(DBFILE))
os.makedirs(HOME + "/config/system")
with open(HOME + "/config/system/general.json", "w") as general:
    general.write('{"Base": {"Version": "4.0.0.0", "Lang": "en"}}')
LIBDIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, LIBDIR)

from loxberry import log as loglib
from loxberry.log import LBLog

failures = 0


def check(name, got, expected):
    global failures
    if got == expected:
        print("ok   %s" % name)
    else:
        failures += 1
        print("FAIL %s: expected %r, got %r" % (name, expected, got))


def case(func):
    """Run a test case. An exception is a failure, not the end of the test."""
    global failures
    try:
        func()
    except Exception as exc:
        failures += 1
        print("FAIL %s: %s: %s" % (func.__name__, type(exc).__name__, exc))


def path(name):
    return "%s/log/%s.log" % (HOME, name)


def new(name, **params):
    params.setdefault("filename", path(name))
    return LBLog(name=name, package="test", loglevel=params.pop("loglevel", 7), **params)


def content(name):
    with open(path(name), encoding="utf-8") as fh:
        return fh.read()


def session(name):
    rows = loglib.get_logs("test", name) or []
    return rows[0] if rows else {}


def threads():
    log = new("threads")
    log.LOGSTART("start")
    errors = []

    def work(nr):
        try:
            for i in range(50):
                log._next_db_check = 0      # normally every 120 seconds
                log.INF("thread %d line %d" % (nr, i))
            if nr == 0:
                log.ERR("from a thread")
        except Exception as exc:
            errors.append("%s: %s" % (type(exc).__name__, exc))

    workers = [threading.Thread(target=work, args=(nr,)) for nr in range(4)]
    for w in workers:
        w.start()
    for w in workers:
        w.join()
    log.LOGEND("end")
    check("threads: no exception", errors[:1], [])
    check("threads: every line is in the logfile", content("threads").count(" line "), 200)
    check("threads: status", session("threads").get("STATUS"), "3")


def continue_session():
    first = new("session")
    first.LOGSTART("start")
    first.WARN("from the first")
    second = LBLog(dbkey=first.get_dbkey())
    check("dbkey: same logfile", second.get_filename(), path("session"))
    second.INF("from the second")
    check("dbkey: first lines are kept", "from the first" in content("session"), True)
    check("dbkey: second lines are added", "from the second" in content("session"), True)
    second.LOGEND("end")
    check("dbkey: warning of the first is kept", session("session").get("STATUS"), "4")
    check("dbkey: session is finished", "LOGENDISO" in session("session"), True)
    try:
        LBLog(dbkey=first.get_dbkey())
        check("dbkey: no package and no open session is refused", "accepted", "ValueError")
    except ValueError:
        check("dbkey: no package and no open session is refused", "ValueError", "ValueError")

    # A finished or unknown session must not stop the script: it gets a new logfile
    old = content("session")
    for what, key in (("finished", first.get_dbkey()), ("unknown", 999999)):
        folder = "%s/log/%s" % (HOME, what)
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            third = LBLog(name="after", package="test", dbkey=key, logdir=folder, loglevel=7)
            third.ERR("after the end")
        files = os.listdir(folder) if os.path.isdir(folder) else []
        check("dbkey %s: new logfile" % what, len(files), 1)
        with open(third.get_filename(), encoding="utf-8") as fh:
            check("dbkey %s: line is written" % what, "after the end" in fh.read(), True)
        check("dbkey %s: reported" % what, "No open log session" in err.getvalue(), True)
        third.LOGSTART("again")
        check("dbkey %s: LOGSTART opens a new session" % what,
              third.get_dbkey() not in (None, key), True)
        third.LOGEND("end")
    check("dbkey: old logfile is not changed", content("session"), old)
    check("dbkey: old session is not changed", session("session").get("STATUS"), "4")


def dbkey_keeps_file():
    first = new("keep")
    first.LOGSTART("start")
    first.INF("important")
    new("keep", dbkey=first.get_dbkey())
    check("dbkey with filename: file is kept",
          os.path.exists(path("keep")) and "important" in content("keep"), True)


def nosession():
    log = new("nosession", nosession=True)
    log.LOGSTART("daemon")
    log.WARN("careful")
    entry = session("nosession")
    check("nosession: listed in the Log Manager", entry.get("FILENAME"), path("nosession"))
    check("nosession: status", entry.get("STATUS"), "4")
    again = new("nosession", nosession=True)
    again.INF("next start")
    check("nosession: no second entry", len(loglib.get_logs("test", "nosession")), 1)
    check("nosession: status is kept", session("nosession").get("STATUS"), "4")


def without_logend():
    code = ("from loxberry.log import LBLog\n"
            "log = LBLog(name='crash', package='test', filename=%r, loglevel=7)\n"
            "log.LOGSTART('start')\nlog.ERR('bad')\nlog.INF('more')\n"
            "raise SystemExit(1)\n" % path("crash"))
    subprocess.run([sys.executable, "-c", code],
                   env=dict(os.environ, PYTHONPATH=LIBDIR))
    check("without LOGEND: status", session("crash").get("STATUS"), "3")


def other_types():
    log = new("types")
    log.LOGSTART("start")
    log.DEB({"a": 1})
    log.DEB(ValueError("oops"))
    log.INF("bad \udce4 character")
    log.LOGEND("end")
    check("types: dict at debug level", "{'a': 1}" in content("types"), True)
    check("types: exception at debug level", "oops" in content("types"), True)
    check("types: undecodable character", "\\udce4" in content("types"), True)


def without_message():
    log = new("none")
    log.LOGSTART(None)
    log.LOGEND(None)
    check("LOGSTART(None), LOGEND(None): no text in the logfile", "None" in content("none"), False)
    check("LOGEND(None): session is finished", "LOGENDISO" in session("none"), True)


def output_encoding():
    raw = io.BytesIO()
    out = io.TextIOWrapper(raw, encoding="ascii", write_through=True)
    with contextlib.redirect_stdout(out):
        log = new("ascii", stdout=True)
        log.LOGSTART("start")
        log.INF("Küche \udce4")
        log.LOGEND("end")
    check("output without umlauts: characters are replaced",
          b"<INFO> K\\xfcche \\udce4" in raw.getvalue(), True)
    check("output without umlauts: logfile is complete", "Küche" in content("ascii"), True)


def without_file():
    for nosession in (False, True):
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            log = LBLog(name="nofile", nofile=True, stderr=True, loglevel=7, nosession=nosession)
            log.LOGSTART("start")
            log.INF("one")
            log.LOGEND("end")
        check("nofile, nosession=%s: line is on stderr" % nosession,
              "<INFO> one" in err.getvalue(), True)


def file_not_writable():
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        log = new("dir", filename=HOME, append=True)    # a folder, not a file
        log.LOGSTART("start")
        log.ERR("one")
        log.LOGEND("end")
    check("logfile not writable: reported once", err.getvalue().count("cannot write"), 1)


def sticky_directory():
    """A log of root in a directory like /tmp stays writable for root: it cannot
    open a file of another user there (fs.protected_regular)"""
    if sys.platform == "win32" or os.geteuid() != 0:
        print("skip sticky directory: needs root")
        return
    folder = HOME + "/sticky"
    os.mkdir(folder)
    os.chmod(folder, 0o1777)
    chown = loglib._chown_loxberry
    # A test machine has no user loxberry, any other user will do
    loglib._chown_loxberry = lambda file: os.chown(file, 65534, 65534)
    try:
        log = new("sticky", filename=folder + "/sticky.log")
        with contextlib.redirect_stderr(io.StringIO()):
            log.LOGSTART("start")
            log.INF("one")
            log.ERR("two")
            log.LOGEND("end")
    finally:
        loglib._chown_loxberry = chown
    with open(folder + "/sticky.log", encoding="utf-8") as fh:
        text = fh.read()
    check("sticky directory: all lines are written",
          [s in text for s in ("<INFO> one", "<ERROR> two", "TASK FINISHED")], [True] * 3)
    check("sticky directory: file stays with root", os.stat(folder + "/sticky.log").st_uid, 0)


def database_locked():
    log = new("locked")
    log.LOGSTART("start")
    log._dbh.execute("PRAGMA busy_timeout = 50;")
    other = sqlite3.connect(DBFILE)
    other.execute("BEGIN IMMEDIATE;")
    log.ERR("while locked")
    other.rollback()
    check("database locked: line is in the logfile", "while locked" in content("locked"), True)
    log.LOGEND("end")
    check("database locked: status after LOGEND", session("locked").get("STATUS"), "3")
    other.execute("BEGIN IMMEDIATE;")       # fails if LBLog left a transaction open
    other.rollback()
    other.close()


def database_damaged():
    for name in os.listdir(os.path.dirname(DBFILE)):
        os.unlink(os.path.join(os.path.dirname(DBFILE), name))
    with open(DBFILE, "w") as fh:
        fh.write("this is not a database " * 100)
    log = new("damaged")
    log.LOGSTART("start")
    log.ERR("still logged")
    log.LOGEND("end")
    check("database damaged: line is in the logfile", "still logged" in content("damaged"), True)


def not_utf8():
    """Python returns a file name that is not valid UTF-8 with a lone surrogate (#1757)"""
    text = os.fsdecode(b"file_\xfc.txt")
    shown = "file_\\udcfc.txt"

    log = new("surrogate")
    log.LOGSTART(text)
    other = sqlite3.connect(DBFILE, timeout=0.1)
    other.execute("BEGIN IMMEDIATE;")       # fails if LBLog left a transaction open
    other.rollback()
    log.ERR(text)
    log.LOGEND(text)
    other.execute("BEGIN IMMEDIATE;")
    other.rollback()
    other.close()
    found = session("surrogate")
    check("not UTF-8: LOGSTART", found.get("LOGSTARTMESSAGE"), shown)
    check("not UTF-8: LOGEND", found.get("LOGENDMESSAGE"), shown)
    check("not UTF-8: ERR", found.get("ATTENTIONMESSAGES"), "<ERROR> " + shown)
    check("not UTF-8: lines in the logfile", content("surrogate").count(shown), 3)

    log = new("valid")
    log.LOGSTART("Gr\u00fc\u00dfe \U0001f600")
    log.LOGEND("end")
    check("valid UTF-8 is not changed", session("valid").get("LOGSTARTMESSAGE"), "Gr\u00fc\u00dfe \U0001f600")

    if sys.platform != "win32":
        log = new("name", filename=os.fsdecode(os.fsencode(HOME) + b"/log/file_\xfc.log"))
        log.LOGSTART("start")
        log.LOGEND("end")
        # get_logs hides it without nofilter: there is no file with the replaced name
        found = loglib.get_logs("test", "name", nofilter=True) or [{}]
        check("not UTF-8: file name", found[0].get("LOGENDMESSAGE"), "end")

    os.makedirs(HOME + "/data/system", exist_ok=True)
    loglib.notify("test", "surrogate", text)
    check("not UTF-8: notification",
          [n.get("MESSAGE") for n in loglib.get_notifications("test", "surrogate") or []], [shown])


for func in (threads, continue_session, dbkey_keeps_file, nosession, without_logend,
             other_types, without_message,
             output_encoding, not_utf8, without_file, file_not_writable, sticky_directory, database_locked, database_damaged):
    case(func)

shutil.rmtree(HOME, ignore_errors=True)
print("\n%s" % ("%d check(s) failed" % failures if failures else "All checks passed"))
sys.exit(1 if failures else 0)
