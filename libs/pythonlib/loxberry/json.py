# -*- coding: utf-8 -*-
"""
loxberry.json - Python port of the Perl master library LoxBerry::JSON.

A JSON file object: open a file, work with the returned dict/list (by
reference), then write it back. write() only writes if the content actually
changed (important to spare the SD card). Optional file locking.

Usage:
    from loxberry.json import LoxBerryJSON

    jsonobj = LoxBerryJSON()
    cfg = jsonobj.open(filename="/opt/loxberry/config/plugins/x/cfg.json")
    cfg["MAIN"]["enabled"] = True     # mutate the returned object
    jsonobj.write()

    # or write automatically on garbage collection / context exit:
    with LoxBerryJSON() as jsonobj:
        cfg = jsonobj.open(filename=..., writeonclose=True)
        cfg["x"] = 1

With lockexclusive=True the file stays locked from open() until close(), the
end of the with block or the end of the object. Use it for changes that must
not be lost when another process changes the same file at the same time.

locktimeout is the number of seconds open() and write() wait for the lock.
Without it open() waits until the lock is free, write() up to 30 seconds.

Note: inside the loxberry package "import json" resolves to the Python standard
library (absolute imports), so this module name does not shadow it.
"""

from __future__ import annotations

import errno
import json as _json
import os
import sys
import time

__version__ = "2.2.1.5"

try:
    import fcntl  # POSIX file locking
    _HAVE_FCNTL = True
except ImportError:
    _HAVE_FCNTL = False


def _encode(obj, pretty=True):
    if pretty:
        return _json.dumps(obj, indent=3, sort_keys=True, ensure_ascii=False) + "\n"
    return _json.dumps(obj, sort_keys=True, ensure_ascii=False)


class LoxBerryJSON(object):
    def __init__(self):
        self.filename = None
        self.writeonclose = False
        self.readonly = False
        self.lockexclusive = False
        self.locktimeout = None
        self._jsonobj = None
        self._baseline = None
        self._createfile = False
        self._lockfh = None     # keeps the lock with lockexclusive

    # ------------------------------------------------------------------
    def parse(self, jsonstring):
        if not jsonstring:
            jsonstring = "{}"
        self._jsonobj = _json.loads(jsonstring)
        return self._jsonobj

    def open(self, filename=None, writeonclose=False, readonly=False,
             lockexclusive=False, locktimeout=None):
        if filename is None:
            raise ValueError("LoxBerryJSON.open: Parameter filename is empty.")
        self.filename = filename
        self.writeonclose = writeonclose
        self.readonly = readonly
        self.lockexclusive = lockexclusive
        self.locktimeout = locktimeout

        self.close()
        self._jsonobj = None    # never write the previous file's content
        if not os.path.exists(filename) and (readonly or not lockexclusive):
            self._createfile = True
            self._jsonobj = {}
        else:
            try:
                fh = self._open_locked()
            except OSError:
                return None
            if fh is None:
                return None
            try:
                content = fh.read()
                self._createfile = not content
                self.parse(content)
            except Exception:
                fh.close()
                raise
            if lockexclusive:
                self._lockfh = fh
            else:
                fh.close()

        # Baseline for the "only write if changed" comparison
        self._baseline = _encode(self._jsonobj)
        return self._jsonobj

    def _open_locked(self):
        """Open the file for reading and lock it. None if there is no lock."""
        if self.lockexclusive and not self.readonly:
            try:
                fd = self._open_rw()
                fh = os.fdopen(fd, "r+", encoding="utf-8")
            except PermissionError:
                fh = open(self.filename, "r", encoding="utf-8")
        else:
            fh = open(self.filename, "r", encoding="utf-8")
        if _HAVE_FCNTL and (self.lockexclusive or not self.readonly):
            mode = fcntl.LOCK_EX if self.lockexclusive else fcntl.LOCK_SH
            if not self._lock(fh, mode, self.locktimeout, "open"):
                fh.close()
                return None
        return fh

    def _open_rw(self):
        """Open the file for reading and writing, create it if it is missing.

        An existing file is opened without O_CREAT, like LoxBerry::JSON does.
        With O_CREAT the kernel (fs.protected_regular) refuses root to open a
        file of loxberry in a sticky directory like /run/shm or /tmp.
        """
        try:
            return os.open(self.filename, os.O_RDWR)
        except FileNotFoundError:
            return os.open(self.filename, os.O_RDWR | os.O_CREAT, 0o666)

    def close(self):
        """Release the lock of lockexclusive. Does not write."""
        fh, self._lockfh = self._lockfh, None
        if fh is not None:
            try:
                fh.close()
            except OSError:
                pass    # disk full: write() has already returned None

    def write(self):
        if self.readonly:
            return None
        if self._jsonobj is None or self.filename is None:
            return None

        new_content = _encode(self._jsonobj)
        created = self._createfile and self._lockfh is not None
        if new_content == self._baseline and not created \
                and os.path.exists(self.filename):
            # Nothing changed - do not touch the file (spare the SD card)
            return None

        if self._lockfh is not None:
            # The file is already open and locked. Keep the lock.
            try:
                self._write_content(self._lockfh, new_content)
            except OSError:
                return None
            return self._written(new_content)

        # Open read-write without truncating (see _open_rw), NOT mode "w":
        # "w" empties the file the moment it is opened - before the lock is
        # held. While a competing writer holds the lock the file therefore
        # sits at 0 bytes, and it stays empty for good if this process dies
        # in that window. Truncate after writing instead. Mode 0o666 lets the
        # umask decide, exactly as open(..., "w") did.
        try:
            fd = self._open_rw()
        except OSError:
            return None
        try:
            fh = os.fdopen(fd, "r+", encoding="utf-8")
        except OSError:
            os.close(fd)
            return None

        try:
            with fh:
                if not self._lock_exclusive(fh):
                    return None
                self._write_content(fh, new_content)
        except OSError:
            return None
        return self._written(new_content)

    @staticmethod
    def _write_content(fh, content):
        fh.seek(0)
        fh.write(content)
        fh.truncate()
        fh.flush()

    def _written(self, content):
        self._chown_loxberry()
        self._baseline = content
        self._createfile = False
        return 1

    # ------------------------------------------------------------------
    def get_filename(self, newfilename=None):
        if newfilename:
            self.filename = newfilename
        return self.filename

    def param(self, query=None):
        """Dotted access. Without query returns the flattened keys; with a
        dotted query (e.g. 'Base.Lang' or 'list.0.name') returns the scalar."""
        if not query:
            return list(self.flatten().keys())
        ref = self._jsonobj
        for part in query.split("."):
            if isinstance(ref, list):
                try:
                    ref = ref[int(part)]
                except (ValueError, IndexError):
                    return None
            elif isinstance(ref, dict):
                ref = ref.get(part)
            else:
                break
        if isinstance(ref, (dict, list)):
            return None
        return ref

    def flatten(self, prefix=None):
        """Return a flat dict with dotted keys (HashDelimiter/ArrayDelimiter '.')."""
        obj = self._jsonobj
        if prefix:
            obj = {prefix: obj}
        elif isinstance(obj, list):
            obj = {"data": obj}
        result = {}

        def _walk(node, path):
            if isinstance(node, dict):
                if not node:
                    result[path] = {}
                for k, v in node.items():
                    _walk(v, "%s.%s" % (path, k) if path else str(k))
            elif isinstance(node, list):
                if not node:
                    result[path] = []
                for i, v in enumerate(node):
                    _walk(v, "%s.%s" % (path, i) if path else str(i))
            else:
                result[path] = node

        _walk(obj, "")
        return result

    def encode(self, pretty=False):
        return _encode(self._jsonobj, pretty=bool(pretty))

    @staticmethod
    def find(obj, predicate):
        """Return the keys/indices of obj whose value satisfies predicate.

        In contrast to the Perl version (which evals a string expression),
        pass a Python callable, e.g. find(mylist, lambda v: v['x'] == 1).
        """
        result = []
        if isinstance(obj, list):
            for i, v in enumerate(obj):
                if predicate(v):
                    result.append(i)
        elif isinstance(obj, dict):
            for k, v in obj.items():
                if predicate(v):
                    result.append(k)
        return result

    @staticmethod
    def escape(s):
        """Escape a string for inclusion in a single-quoted JS string."""
        if not s:
            return s
        return (s.replace("\\", "\\\\").replace("\r", "\\r")
                 .replace("\n", "\\n").replace("'", "\\'"))

    def jsblock(self, varname="jsondata"):
        """Return a JS statement 'varname = JSON.parse('...');'."""
        js = self.encode()
        if js:
            return "%s = JSON.parse('%s');\n" % (varname, LoxBerryJSON.escape(js))
        return "// LoxBerryJSON.jsblock: JSON Encoder failed.\n"

    # ------------------------------------------------------------------
    def _lock_exclusive(self, fh):
        """Take LOCK_EX with a timeout, mirroring LoxBerry::JSON->write():
        30s by default, instead of blocking forever on a stuck lock holder."""
        if not _HAVE_FCNTL:
            return True
        timeout = self.locktimeout if self.locktimeout is not None else 30
        return self._lock(fh, fcntl.LOCK_EX, timeout, "write")

    def _lock(self, fh, mode, timeout, caller):
        """Lock fh, retrying every 50ms until the timeout (None = wait) expires.

        Returns True if the lock is held (or if the filesystem cannot lock at
        all - working unlocked is what this library did before).
        """
        if timeout is None:
            try:
                fcntl.flock(fh, mode)
            except OSError:
                pass
            return True
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(fh, mode | fcntl.LOCK_NB)
                return True
            except OSError as e:
                if e.errno not in (errno.EACCES, errno.EAGAIN):
                    # Locking unsupported on this filesystem - carry on unlocked.
                    return True
            if time.monotonic() >= deadline:
                sys.stderr.write(
                    "LoxBerryJSON.%s: ERROR Could not get lock "
                    "after %s seconds: %s\n" % (caller, timeout, self.filename)
                )
                return False
            time.sleep(0.05)

    def _chown_loxberry(self):
        try:
            import pwd

            pw = pwd.getpwnam("loxberry")
            os.chown(self.filename, pw.pw_uid, pw.pw_gid)
        except Exception:
            pass

    # writeonclose support
    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        if self.writeonclose:
            self.write()
        self.close()
        return False

    def __del__(self):
        try:
            if self.writeonclose:
                self.write()
            self.close()
        except Exception:
            pass
