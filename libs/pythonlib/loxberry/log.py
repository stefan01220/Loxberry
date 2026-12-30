# -*- coding: utf-8 -*-
"""
loxberry.log - Python port of the Perl master library LoxBerry::Log.

Provides the LBLog logging class (with a session registered in LoxBerry's
SQLite log database, so the log appears in the LoxBerry Log Manager) and the
notification functions (notify, get_notification_count, ...).

Usage:
    from loxberry.log import LBLog
    log = LBLog(name="mylog", package="myplugin", addtime=True)
    log.LOGSTART("Task started")
    log.INF("Doing something")
    log.ERR("Something went wrong")
    log.LOGEND("Task finished")

    from loxberry import log
    log.notify("myplugin", "mylog", "A message", error=True)
    err, ok, total = log.get_notification_count("myplugin")

Note: the SQLite schema and the logfile format match the Perl master. Not every
incidental internal attribute of the Perl object is mirrored into logs_attr -
the attributes the Log Manager uses (STATUS, PLUGINTITLE, LOGSTART/ENDMESSAGE,
LOGSTARTBYTE, ...) are. notify_send_mail (E-Mail dispatch) is not ported yet.
"""

from __future__ import annotations

import glob
import os
import sqlite3
import stat
import subprocess
import sys
import threading
import time as _time
from datetime import datetime

from . import system

__version__ = "3.0.0.5"

SEVERITYLIST = {
    0: "EMERGE", 1: "ALERT", 2: "CRITICAL", 3: "ERROR",
    4: "WARNING", 5: "OK", 6: "INFO", 7: "DEBUG",
}

_DEBUG = bool(os.environ.get("LOXBERRY_LOG_DEBUG"))


def _logdbfile():
    return "%s/log/system_tmpfs/logs_sqlite.dat" % system.lbhomedir


def _notifydbfile():
    return "%s/notifications_sqlite.dat" % system.lbsdatadir


def _db_text(value):
    """Text for SQLite, which only takes valid UTF-8. A character that cannot be
    encoded (e.g. from a file name) is replaced, as in the logfile."""
    if isinstance(value, str):
        return value.encode("utf-8", "backslashreplace").decode("utf-8")
    return value


def _chown_loxberry(path):
    try:
        import pwd

        st = os.stat(path)
        if pwd.getpwuid(st.st_uid).pw_name != "loxberry":
            pw = pwd.getpwnam("loxberry")
            os.chown(path, pw.pw_uid, pw.pw_gid)
    except Exception:
        pass


# ---------------------------------------------------------------------------
# Log session database (logs / logs_attr)
# ---------------------------------------------------------------------------
def _log_db_init():
    """Open the log database, or return None if it cannot be used right now."""
    dbfile = _logdbfile()
    dbh = None
    try:
        # A daemon logs from several threads (e.g. MQTT callbacks). LBLog
        # serializes the access with its own lock.
        dbh = sqlite3.connect(dbfile, timeout=5.0, check_same_thread=False)
        dbh.execute("PRAGMA journal_mode = wal;")
        dbh.execute("PRAGMA busy_timeout = 5000;")
        dbh.execute("""CREATE TABLE IF NOT EXISTS logs (
            PACKAGE VARCHAR(255) NOT NULL,
            NAME VARCHAR(255) NOT NULL,
            FILENAME VARCHAR (2048) NOT NULL,
            LOGSTART DATETIME,
            LOGEND DATETIME,
            LASTMODIFIED DATETIME NOT NULL,
            LOGKEY INTEGER PRIMARY KEY
        )""")
        dbh.execute("""CREATE TABLE IF NOT EXISTS logs_attr (
            keyref INTEGER NOT NULL,
            attrib VARCHAR(255) NOT NULL,
            value VARCHAR(255),
            PRIMARY KEY ( keyref, attrib )
        )""")
        dbh.commit()
    except sqlite3.Error as exc:
        if _DEBUG:
            print("log_db_init: %s" % exc)
        if dbh is not None:
            dbh.close()
        return None
    _chown_loxberry(dbfile)
    return dbh


class LBLog(object):
    def __init__(self, name=None, filename=None, logdir=None, append=False,
                 package=None, loglevel=None, stderr=False, stdout=False,
                 nofile=False, addtime=False, dbkey=None, nosession=False):
        self.name = name
        self.filename = filename
        self.logdir = logdir
        self.append = append
        self.package = package
        self.loglevel = loglevel
        self.stderr = stderr
        self.stdout = stdout
        self.nofile = nofile
        self.autoraise = 1
        self.addtime = addtime
        self.dbkey = dbkey
        self.nosession = nosession
        self.loglevel_is_static = False

        self._fh = None
        self._dbh = None
        self._next_db_check = 0
        self._plugindb_timestamp = 0
        self.STATUS = None
        self.ATTENTIONMESSAGES = ""
        self.LOGSTARTMESSAGE = None
        self.LOGENDMESSAGE = None
        self.LOGSTARTBYTE = 0
        self.PLUGINTITLE = None
        self._isplugin = 0
        self._logend_called = False
        self._lock = threading.RLock()
        self._file_error_shown = False

        # Continue the session of another process. Its logfile must never be
        # deleted, therefore always append.
        if self.dbkey and not self.nofile:
            self._dbh = _log_db_init()
            if self._db(self._log_db_load_session) or self.filename:
                self.append = True
            else:
                # Finished or unknown session: the script must go on, with a
                # new logfile
                sys.stderr.write("LBLog: No open log session with dbkey %s, "
                                 "starting a new log\n" % self.dbkey)
                self.dbkey = None

        if system.is_enabled(self.nosession):
            self.append = True

        if not self.nofile:
            if not self.package:
                if system.lbpplugindir:
                    self.package = system.lbpplugindir
                if not self.package:
                    raise ValueError("A 'package' must be defined if this log is not from a plugin")

            if not self.logdir and not self.filename and system.lbplogdir \
                    and os.path.exists(system.lbplogdir):
                self.logdir = system.lbplogdir

            if self.logdir and not self.filename:
                self.filename = "%s/%s_%s.log" % (
                    self.logdir, system.currtime("filehires"), self.name)
            elif not self.filename:
                if system.lbplogdir and os.path.exists(system.lbplogdir):
                    self.filename = "%s/%s_%s.log" % (
                        system.lbplogdir, system.currtime("filehires"), self.name)
                else:
                    raise ValueError("Cannot determine plugin log directory")

        # Loglevel
        if self.loglevel is None:
            pd = system.plugindata(self.package)
            if pd and pd.get("PLUGINDB_LOGLEVEL") is not None:
                self.loglevel = int(_numify(pd.get("PLUGINDB_LOGLEVEL")))
            else:
                self.loglevel = 7
                self.loglevel_is_static = True
        else:
            self.loglevel = int(self.loglevel)
            self.loglevel_is_static = True

        if not self.append and not self.nofile:
            try:
                os.unlink(self.filename)
            except OSError:
                pass
            d = os.path.dirname(self.filename)
            if d and not os.path.isdir(d):
                try:
                    # Every folder created here belongs to loxberry, not only
                    # the last one (#1612)
                    missing = []
                    p = d
                    while p and not os.path.isdir(p):
                        missing.append(p)
                        p = os.path.dirname(p)
                    os.makedirs(d, exist_ok=True)
                    for m in missing:
                        _chown_loxberry(m)
                except OSError:
                    pass

        if not self.nofile and self.append and not self.dbkey:
            self._dbh = _log_db_init()
            self.dbkey = self._db(self._log_db_query_id)
            if system.is_enabled(self.nosession):
                if self.dbkey:
                    self._db(self._log_db_load_attrs)
                else:
                    self.dbkey = self._db(self._log_db_logstart)

    # ------------------------------------------------------------------
    def loglevel_get(self):
        return self.loglevel

    def get_filename(self):
        return self.filename

    def get_dbkey(self):
        return self.dbkey

    # ------------------------------------------------------------------
    def _open(self):
        if self._fh is None and not self.nofile:
            try:
                self._fh = open(self.filename, "a", encoding="utf-8",
                                errors="backslashreplace")
            except OSError as exc:
                self._file_error(exc)
                return
            # A logfile created by root belongs to loxberry, so that
            # log_maint.pl (runs as loxberry) can gzip and truncate it (#1612)
            # Not in a sticky directory like /tmp: there, root could not open the
            # file again (fs.protected_regular), like LoxBerry::Log
            if os.geteuid() == 0 and not (os.stat(
                    os.path.dirname(self.filename) or ".").st_mode & stat.S_ISVTX):
                _chown_loxberry(self.filename)

    def _file_error(self, exc):
        """A log that cannot be written must not stop the script."""
        if not self._file_error_shown:
            self._file_error_shown = True
            sys.stderr.write("LBLog: cannot write logfile %s: %s\n" % (self.filename, exc))

    def close(self):
        with self._lock:
            if self._fh is not None:
                try:
                    self._fh.close()
                except Exception as exc:
                    self._file_error(exc)
                self._fh = None

    # ------------------------------------------------------------------
    def write(self, severity, s):
        with self._lock:
            self._write(severity, str(s))

    def _write(self, severity, s):
        # Periodic session existence check (re-create if the row is gone)
        if not self.nofile and (not self._next_db_check or _time.time() > self._next_db_check):
            if self._dbh is None:
                self._dbh = _log_db_init()
            self._db(self._recreate_session)
            self._next_db_check = _time.time() + 120

        # Dynamic loglevel change from the plugin database
        if not self.loglevel_is_static:
            changed = system.plugindb_changed_time()
            if changed != self._plugindb_timestamp:
                self._plugindb_timestamp = changed
                newlevel = system.pluginloglevel(self.package)
                newlevel = int(_numify(newlevel))
                if 0 <= newlevel <= 7 and newlevel != self.loglevel:
                    old = self.loglevel
                    self.loglevel = newlevel
                    self.write(-1, "<INFO> User changed loglevel from %s to %s" % (old, newlevel))

        # Autoraise
        if 0 <= severity <= 2 and self.loglevel < 6 and self.autoraise == 1:
            self.loglevel = 6
            self.loglevel_is_static = True

        # Track highest severity (lowest number)
        if severity >= 0 and (self.STATUS is None or severity < int(self.STATUS)):
            self.STATUS = str(severity)
            # Store it now: the script may end without LOGEND
            self._db(self._log_db_store_status)

        # Collect attention messages (warnings and worse)
        if 0 <= severity <= 4:
            if self.ATTENTIONMESSAGES:
                self.ATTENTIONMESSAGES += "\n"
            self.ATTENTIONMESSAGES += "<%s> %s" % (SEVERITYLIST[severity], s)
            if len(self.ATTENTIONMESSAGES) > 6000:
                self.ATTENTIONMESSAGES = self.ATTENTIONMESSAGES[-5800:]
                nl = self.ATTENTIONMESSAGES.find("\n")
                if nl != -1:
                    self.ATTENTIONMESSAGES = self.ATTENTIONMESSAGES[nl + 1:]

        # Filter by loglevel
        if (self.loglevel != 0 and severity <= self.loglevel) or severity < 0:
            currtime = ""
            if self.addtime and severity > -2:
                currtime = system.currtime("hrtimehires") + " "
            if severity == 7 or severity < 0:
                string = currtime + s + "\n"
            else:
                string = currtime + "<%s> %s\n" % (SEVERITYLIST[severity], s)

            if not self.nofile and self.loglevel != 0:
                self._open()
                if self._fh:
                    try:
                        self._fh.write(string)
                    except OSError as exc:
                        self._file_error(exc)
            if self.stderr:
                self._print(sys.stderr, string)
            if self.stdout:
                self._print(sys.stdout, string)

    @staticmethod
    def _print(stream, string):
        """Characters the output cannot encode must not stop the script."""
        try:
            stream.write(string)
        except UnicodeEncodeError:
            encoding = stream.encoding or "ascii"
            stream.write(string.encode(encoding, "backslashreplace").decode(encoding))

    # ------------------------------------------------------------------
    # Severity methods
    def _msg(self, severity, s):
        with self._lock:
            self.write(severity, s)
            self.close()

    def DEB(self, s):
        self._msg(7, s)

    def INF(self, s):
        self._msg(6, s)

    def OK(self, s):
        self._msg(5, s)

    def WARN(self, s):
        self._msg(4, s)

    def ERR(self, s):
        self._msg(3, s)

    def CRIT(self, s):
        self._msg(2, s)

    def ALERT(self, s):
        self._msg(1, s)

    def EMERGE(self, s):
        self._msg(0, s)

    # ------------------------------------------------------------------
    def LOGSTART(self, s=""):
        with self._lock:
            self._logstart("" if s is None else str(s))

    def _logstart(self, s):
        # With nofile there may be no filename at all
        file_exists = bool(self.filename) and os.path.exists(self.filename)
        if not system.is_enabled(self.nosession):
            try:
                self.LOGSTARTBYTE = os.path.getsize(self.filename) if file_exists else 0
            except OSError:
                self.LOGSTARTBYTE = 0
            self.write(-2, "=" * 80)
            self.write(-2, "<LOGSTART> " + system.currtime() + " TASK STARTED")
            self.write(-2, "<LOGSTART> " + s)
        if s:
            self.LOGSTARTMESSAGE = s

        is_files = [os.path.basename(f) for f in
                    glob.glob("%s/is_*.cfg" % system.lbsconfigdir)]
        is_file_str = " ".join(is_files)
        if is_file_str:
            is_file_str = "( " + is_file_str + " )"

        plugin = system.plugindata(self.package)
        if plugin and plugin.get("PLUGINDB_TITLE"):
            self.PLUGINTITLE = plugin.get("PLUGINDB_TITLE")
            self._isplugin = 1

        if not system.is_enabled(self.nosession) or not file_exists:
            self.write(-1, "<INFO> LoxBerry Version %s %s" % (system.lbversion(), is_file_str))
            if plugin:
                self.write(-1, "<INFO> %s Version %s" % (
                    plugin.get("PLUGINDB_TITLE"), plugin.get("PLUGINDB_VERSION")))
            self.write(-1, "<INFO> Loglevel: %s" % self.loglevel)

        if system.is_enabled(self.nosession):
            self.OK(s)

        if not self.nofile:
            if self._dbh is None:
                self._dbh = _log_db_init()
            if not system.is_enabled(self.nosession):
                self.dbkey = self._db(self._log_db_logstart)
        self.close()

    def LOGEND(self, s=""):
        with self._lock:
            self._logend("" if s is None else str(s))

    def _logend(self, s):
        if not system.is_enabled(self.nosession):
            if s:
                self.write(-2, "<LOGEND> " + s)
            self.write(-2, "<LOGEND> " + system.currtime() + " TASK FINISHED")
        if s:
            self.LOGENDMESSAGE = s
        if self.STATUS is None:
            self.STATUS = 5
        if not self.nofile:
            if self._dbh is None:
                self._dbh = _log_db_init()
            if not self.dbkey:
                self.dbkey = self._db(self._log_db_query_id)
            self._db(self._log_db_logend)
        self._logend_called = True
        self.close()

    # ------------------------------------------------------------------
    # DB helpers
    def _db(self, func):
        """Run a DB helper. If the database is locked, damaged or gone, the
        logfile is still written and the script goes on."""
        try:
            return func()
        except (sqlite3.Error, UnicodeError) as exc:
            if _DEBUG:
                print("log database: %s" % exc)
            try:
                # Otherwise an open transaction would lock out everyone else
                self._dbh.rollback()
            except sqlite3.Error:
                pass
            return None

    def _log_db_load_session(self):
        """Take over package, name, filename and the attributes of the session
        self.dbkey. Returns None if it does not exist or is finished."""
        if self._dbh is None:
            return None
        row = self._dbh.execute(
            "SELECT PACKAGE, NAME, FILENAME FROM logs WHERE LOGKEY = ? AND LOGEND IS NULL;",
            (self.dbkey,)).fetchone()
        if not row:
            return None
        self.package, self.name, self.filename = row
        attrs = self._log_db_load_attrs()
        if self.loglevel is None and attrs.get("loglevel"):
            self.loglevel = int(_numify(attrs["loglevel"]))
        return self.dbkey

    def _log_db_load_attrs(self):
        attrs = dict(self._dbh.execute(
            "SELECT attrib, value FROM logs_attr WHERE keyref = ?;", (self.dbkey,)))
        self.STATUS = attrs.get("STATUS")
        self.ATTENTIONMESSAGES = attrs.get("ATTENTIONMESSAGES") or ""
        self.LOGSTARTMESSAGE = attrs.get("LOGSTARTMESSAGE")
        self.LOGSTARTBYTE = attrs.get("LOGSTARTBYTE") or 0
        return attrs

    def _log_db_store_status(self):
        """Store STATUS, unless the session already has a more severe one."""
        if self._dbh is None or not self.dbkey:
            return
        self._dbh.execute(
            "INSERT OR REPLACE INTO logs_attr (keyref, attrib, value) "
            "SELECT ?, 'STATUS', ? WHERE NOT EXISTS (SELECT 1 FROM logs_attr "
            "WHERE keyref = ? AND attrib = 'STATUS' AND CAST(value AS INTEGER) <= ?);",
            (self.dbkey, self.STATUS, self.dbkey, int(self.STATUS)))
        self._dbh.commit()

    def _log_db_query_id(self):
        if not self.filename or self._dbh is None:
            return None
        row = self._dbh.execute(
            "SELECT LOGKEY FROM logs WHERE FILENAME = ? ORDER BY LOGSTART DESC LIMIT 1;",
            (_db_text(self.filename),)).fetchone()
        return row[0] if row else None

    def _log_db_logstart(self):
        if self._dbh is None or not self.package or not self.name or not self.filename:
            return None
        plugin = system.plugindata(self.package)
        if plugin and plugin.get("PLUGINDB_TITLE"):
            self.PLUGINTITLE = plugin.get("PLUGINDB_TITLE")
            self._isplugin = 1
        now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        cur = self._dbh.execute(
            "INSERT INTO logs (PACKAGE, NAME, FILENAME, LOGSTART, LASTMODIFIED) VALUES (?, ?, ?, ?, ?);",
            (_db_text(self.package), _db_text(self.name), _db_text(self.filename), now, now))
        key = cur.lastrowid
        self._store_attrs(key)
        self._dbh.commit()
        return key

    def _log_db_logend(self):
        if self._dbh is None or not self.dbkey:
            return None
        now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        self._dbh.execute("UPDATE logs SET LOGEND = ?, LASTMODIFIED = ? WHERE LOGKEY = ?;",
                          (now, now, self.dbkey))
        self._store_attrs(self.dbkey)
        self._dbh.commit()
        return "Success"

    def _store_attrs(self, key):
        attrs = {
            "STATUS": self.STATUS,
            "PLUGINTITLE": self.PLUGINTITLE,
            "LOGSTARTMESSAGE": self.LOGSTARTMESSAGE,
            "LOGENDMESSAGE": self.LOGENDMESSAGE,
            "LOGSTARTBYTE": self.LOGSTARTBYTE,
            "ATTENTIONMESSAGES": self.ATTENTIONMESSAGES,
            "loglevel": self.loglevel,
            "_ISPLUGIN": self._isplugin if self._isplugin else None,
        }
        for attrib, value in attrs.items():
            if value is None or value == "":
                continue
            self._dbh.execute(
                "INSERT OR REPLACE INTO logs_attr (keyref, attrib, value) VALUES (?, ?, ?);",
                (key, attrib, _db_text(str(value))))

    def _recreate_session(self):
        """Re-insert the session row if it disappeared (tmpfs was cleared)."""
        if self._dbh is None or not self.dbkey:
            return
        row = self._dbh.execute("SELECT LOGKEY FROM logs WHERE LOGKEY = ?;",
                                (self.dbkey,)).fetchone()
        if row:
            return
        now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        self._dbh.execute(
            "INSERT INTO logs (PACKAGE, NAME, FILENAME, LOGSTART, LASTMODIFIED, LOGKEY) "
            "VALUES (?, ?, ?, ?, ?, ?);",
            (_db_text(self.package), _db_text(self.name), _db_text(self.filename),
             now, now, self.dbkey))
        self._store_attrs(self.dbkey)
        self._dbh.commit()


def _numify(value):
    if value is None:
        return 0
    if isinstance(value, bool):
        return 1 if value else 0
    if isinstance(value, (int, float)):
        return value
    import re
    m = re.match(r"\s*(-?\d+(?:\.\d+)?)", str(value))
    if not m:
        return 0
    num = m.group(1)
    return float(num) if "." in num else int(num)


# ---------------------------------------------------------------------------
# Notifications
# ---------------------------------------------------------------------------
def _notify_db_init():
    dbfile = _notifydbfile()
    try:
        dbh = sqlite3.connect(dbfile, timeout=5.0)
    except sqlite3.Error:
        return None
    dbh.execute("""CREATE TABLE IF NOT EXISTS notifications (
        PACKAGE VARCHAR(255) NOT NULL,
        NAME VARCHAR(255) NOT NULL,
        MESSAGE TEXT,
        SEVERITY INT,
        timestamp DATETIME DEFAULT (datetime('now','localtime')) NOT NULL,
        notifykey INTEGER PRIMARY KEY
    )""")
    dbh.execute("""CREATE TABLE IF NOT EXISTS notifications_attr (
        keyref INTEGER NOT NULL,
        attrib VARCHAR(255) NOT NULL,
        value VARCHAR(255),
        PRIMARY KEY ( keyref, attrib )
    )""")
    dbh.commit()
    return dbh


def _strip_html(message):
    import re
    message = message.replace("<br>", "\\n").replace("<p>", "\\n")
    return re.sub(r"<.+?>", "", message)


def notify(package, name, message, error=False):
    """Insert a notification. error=True -> severity 3 (error), else 6 (info)."""
    severity = 3 if error else 6
    dbh = _notify_db_init()
    if dbh is None:
        return None
    data = {"PACKAGE": package, "NAME": name, "MESSAGE": message, "SEVERITY": severity}
    if system.lbpplugindir:
        data["_ISPLUGIN"] = 1
    else:
        data["_ISSYSTEM"] = 1
    _notify_insert(dbh, data)
    dbh.close()
    _chown_loxberry(_notifydbfile())
    _notify_mqtt_publish()
    # notify_send_mail is not ported yet.


def notify_ext(data):
    """Insert a notification from a data dict (keys PACKAGE, NAME, MESSAGE, SEVERITY, ...)."""
    dbh = _notify_db_init()
    if dbh is None:
        return None
    data = dict(data)
    if not data.get("_ISPLUGIN") and not data.get("_ISSYSTEM"):
        plugin = system.plugindata(data.get("PACKAGE"))
        if system.lbpplugindir or plugin:
            data["_ISPLUGIN"] = 1
        else:
            data["_ISSYSTEM"] = 1
    _notify_insert(dbh, data)
    dbh.close()
    _chown_loxberry(_notifydbfile())
    _notify_mqtt_publish()


def _notify_mqtt_publish():
    """Publish the notification counters to MQTT in the background, like
    LoxBerry::Log (#1618). The shell backgrounds the publisher and exits at
    once, so no zombie process is left behind."""
    publisher = os.path.join(system.lbhomedir, "sbin", "mqtt-notify-publisher.pl")
    if not os.path.isfile(publisher):
        return
    try:
        subprocess.call(["sh", "-c", 'perl "$0" >/dev/null 2>&1 &', publisher],
                        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL)
    except OSError:
        pass


def _notify_insert(dbh, p):
    for field in ("PACKAGE", "NAME", "MESSAGE", "SEVERITY"):
        if not p.get(field):
            raise ValueError("Create notification: No %s defined" % field)
    message = _strip_html(str(p["MESSAGE"]))
    cur = dbh.execute(
        "INSERT INTO notifications (PACKAGE, NAME, MESSAGE, SEVERITY) VALUES (?, ?, ?, ?);",
        (_db_text(p["PACKAGE"]), _db_text(p["NAME"]), _db_text(message), p["SEVERITY"]))
    key = cur.lastrowid
    for attrib, value in p.items():
        if attrib in ("PACKAGE", "NAME", "MESSAGE", "SEVERITY"):
            continue
        dbh.execute(
            "INSERT INTO notifications_attr (keyref, attrib, value) VALUES (?, ?, ?);",
            (key, attrib, _db_text(str(value))))
    dbh.commit()
    return "Success"


def get_notification_count(package=None, name=None, latest=None):
    """Return (error_count, ok_count, total) of notifications."""
    dbh = _notify_db_init()
    if dbh is None:
        return None
    where = ""
    params = []
    if package:
        where += "PACKAGE = ? AND "
        params.append(package)
    if name:
        where += "NAME = ? AND "
        params.append(name)
    q = "SELECT count(*) FROM notifications WHERE " + where
    err = dbh.execute(q + "SEVERITY = 3;", params).fetchone()[0]
    ok = dbh.execute(q + "SEVERITY = 6;", params).fetchone()[0]
    dbh.close()
    return err, ok, err + ok


def get_notifications(package=None, name=None, latest=None, count=None):
    """Return a list of notification dicts (newest first)."""
    dbh = _notify_db_init()
    if dbh is None:
        return None
    where = ""
    params = []
    if package:
        where += "PACKAGE = ? AND "
        params.append(package)
    if name:
        where += "NAME = ? AND "
        params.append(name)
    if where:
        where = "WHERE " + where[:-5] + " "
    q = ("SELECT PACKAGE, NAME, MESSAGE, SEVERITY, timestamp, notifykey "
         "FROM notifications %sORDER BY timestamp DESC" % where)
    if latest:
        q += " LIMIT 1"
    rows = dbh.execute(q, params).fetchall()
    cols = ("PACKAGE", "NAME", "MESSAGE", "SEVERITY", "DATETIME", "KEYREF")
    result = []
    for row in rows:
        entry = dict(zip(cols, row))
        for aref, attrib, value in dbh.execute(
                "SELECT keyref, attrib, value FROM notifications_attr WHERE keyref = ?;",
                (entry["KEYREF"],)).fetchall():
            entry[attrib] = value
        result.append(entry)
    dbh.close()
    return result


def delete_notifications(package=None, name=None):
    """Delete notifications matching package (and optionally name)."""
    dbh = _notify_db_init()
    if dbh is None:
        return None
    where = ""
    params = []
    if package:
        where += "PACKAGE = ? AND "
        params.append(package)
    if name:
        where += "NAME = ? AND "
        params.append(name)
    if not where:
        dbh.close()
        return None
    where = where[:-5]
    keys = [r[0] for r in dbh.execute(
        "SELECT notifykey FROM notifications WHERE " + where, params).fetchall()]
    dbh.execute("DELETE FROM notifications WHERE " + where, params)
    for k in keys:
        dbh.execute("DELETE FROM notifications_attr WHERE keyref = ?;", (k,))
    dbh.commit()
    dbh.close()
    if keys:
        _notify_mqtt_publish()
    return len(keys)


# ---------------------------------------------------------------------------
# get_logs
# ---------------------------------------------------------------------------
def get_logs(package=None, name=None, nofilter=False):
    """Return a list of log-session dicts from the log database."""
    dbh = _log_db_init()
    if dbh is None:
        return None
    q = "SELECT PACKAGE, NAME, FILENAME, LOGSTART, LOGEND, LASTMODIFIED, LOGKEY FROM logs "
    params = []
    if package and name:
        q += "WHERE PACKAGE = ? AND NAME = ? "
        params = [package, name]
    elif package:
        q += "WHERE PACKAGE = ? "
        params = [package]
    q += "ORDER BY PACKAGE, NAME, LASTMODIFIED DESC"

    logs = []
    for row in dbh.execute(q, params).fetchall():
        pkg, nm, filename, logstart, logend, lastmod, logkey = row
        if not nofilter and logstart and not os.path.exists(filename):
            continue
        entry = {"PACKAGE": pkg, "NAME": nm, "FILENAME": filename, "KEY": logkey}

        def _fmt(v):
            try:
                return datetime.strptime(v, "%Y-%m-%d %H:%M:%S")
            except (ValueError, TypeError):
                return None
        so = _fmt(logstart)
        eo = _fmt(logend)
        mo = _fmt(lastmod)
        if so:
            entry["LOGSTARTISO"] = so.strftime("%Y-%m-%dT%H:%M:%S")
            entry["LOGSTARTSTR"] = so.strftime("%d.%m.%Y %H:%M")
        if eo:
            entry["LOGENDISO"] = eo.strftime("%Y-%m-%dT%H:%M:%S")
            entry["LOGENDSTR"] = eo.strftime("%d.%m.%Y %H:%M")
        if mo:
            entry["LASTMODIFIEDISO"] = mo.strftime("%Y-%m-%dT%H:%M:%S")
            entry["LASTMODIFIEDSTR"] = mo.strftime("%d.%m.%Y %H:%M")

        for _kr, attrib, value in dbh.execute(
                "SELECT keyref, attrib, value FROM logs_attr WHERE keyref = ?;",
                (logkey,)).fetchall():
            entry[attrib] = value
        logs.append(entry)
    dbh.close()
    return logs


# Convenience factory (mirrors PHP LBLog::newLog)
def newLog(**params):
    return LBLog(**params)
