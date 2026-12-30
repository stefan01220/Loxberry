#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_ms_credentials.py - Offline test: Miniserver credentials are sent as
UTF-8 Basic auth (#1676), and a wrong Miniserver address does not raise.

A local HTTP server plays the Miniserver, no real one is needed. The requests
themselves are only tested when the Python packages requests (library) and
aiohttp (gateway) are installed, otherwise only the credentials and URLs.

Usage: python3 libs/pythonlib/testing/test_ms_credentials.py
"""

import asyncio
import base64
import http.server
import importlib.util
import os
import sys
import tempfile
import threading
import types
import urllib.parse
import warnings

HERE = os.path.dirname(os.path.abspath(__file__))
GATEWAY = os.path.normpath(os.path.join(HERE, "..", "..", "..", "sbin", "mqtt_gateway.py"))
sys.path.insert(0, os.path.dirname(HERE))

from loxberry import io, system
from loxberry.system import core

USER = "admin"
PASSWORDS = ("plain", "Grüße", "5€", "a:b@c/d#e?f%g", "tab\there")

failures = 0


def check(name, got, expected):
    global failures
    if got == expected:
        print("ok   %s" % name)
    else:
        failures += 1
        print("FAIL %s: expected %r, got %r" % (name, expected, got))


def load_gateway():
    for name in ("aiomqtt", "aiohttp"):
        try:
            __import__(name)
        except ImportError:
            mod = types.ModuleType(name)
            mod.ClientSession = object
            mod.Client = object
            mod.placeholder = True
            sys.modules[name] = mod
    os.environ.setdefault("LBSCONFIG", tempfile.mkdtemp())
    saved_argv = sys.argv
    sys.argv = [GATEWAY]
    try:
        spec = importlib.util.spec_from_file_location("mqtt_gateway_under_test", GATEWAY)
        gw = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(gw)
    finally:
        sys.argv = saved_argv
    return gw


def basic(password):
    return "Basic " + base64.b64encode(("%s:%s" % (USER, password)).encode("utf-8")).decode("ascii")


class Miniserver(http.server.BaseHTTPRequestHandler):
    password = ""
    paths = []

    def do_GET(self):
        ok = self.headers.get("Authorization") == basic(self.password)
        Miniserver.paths.append(self.path)
        body = b'<LL control="x" value="21" Code="200"/>' if ok else b""
        self.send_response(200 if ok else 401)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Miniserver)
threading.Thread(target=server.serve_forever, daemon=True).start()
HOST = "127.0.0.1:%d" % server.server_port


def fulluri(password, host=HOST):
    return "http://%s:%s@%s" % (USER, urllib.parse.quote(password, safe=""), host)


gw = load_gateway()
real_requests = importlib.util.find_spec("requests") is not None
real_aiohttp = not hasattr(sys.modules["aiohttp"], "placeholder")
for name, found in (("requests", real_requests), ("aiohttp", real_aiohttp)):
    if not found:
        print("skip %s is not installed, no requests through it" % name)
miniservers = {}
system.get_miniservers = lambda: miniservers


async def gateway_send(ms):
    import aiohttp
    async with aiohttp.ClientSession() as session:
        return await gw.send_http(session, ms, "vi", "1")


for pw in PASSWORDS:
    Miniserver.password = pw
    miniservers["1"] = {"FullURI": fulluri(pw)}
    check("lib split %r" % pw, core._split_url_credentials(fulluri(pw)),
          ("http://" + HOST, (USER.encode(), pw.encode("utf-8"))))
    if real_requests:
        check("mshttp_call %r" % pw, io.mshttp_call("1", "/dev/x")[:2], ("21", "200"))
        check("mshttp_call2 %r" % pw, io.mshttp_call2("1", "/dev/x")[1]["code"], 200)
        check("ftp port %r" % pw, core._query_miniserver_ftpport({"FullURI": fulluri(pw)}), "21")
    ms = gw.parse_miniservers({"Miniserver": {"1": {"Fulluri": fulluri(pw)}}})["1"]
    check("gateway url %r" % pw, ms["fulluri"], "http://" + HOST)
    check("gateway header %r" % pw, ms["headers"], {"Authorization": basic(pw)})
    if real_aiohttp:
        with warnings.catch_warnings(record=True) as caught:
            warnings.simplefilter("always")
            check("gateway request %r" % pw, asyncio.run(gateway_send(ms)), (True, 200))
        check("gateway no deprecation warning %r" % pw,
              [str(w.message) for w in caught if issubclass(w.category, DeprecationWarning)], [])

# The command reaches the Miniserver complete
if real_requests:
    Miniserver.paths.clear()
    io.mshttp_call("1", "/dev/sps/io/a@b/x\ty\nz")
    check("tab and newline in the command", Miniserver.paths, ["/dev/sps/io/a@b/x%09y%0Az"])

# An address that is no valid URL (miniserver.cgi puts it into brackets)
bad = fulluri("Grüße", "[ms.local:443]:80")
result = gw.parse_miniservers({"Miniserver": {"1": {"Fulluri": fulluri("Grüße")}, "2": {"Fulluri": bad}}})
check("gateway keeps both Miniservers", [m["fulluri"] for m in result.values()],
      ["http://" + HOST, "http://[ms.local:443]:80"])
if real_aiohttp:
    check("gateway request to a wrong address", asyncio.run(gateway_send(result["2"])), (False, None))
miniservers["2"] = {"FullURI": bad}
check("mshttp_call with a wrong address", io.mshttp_call("2", "/dev/x"), (None, None, None))
content, info = io.mshttp_call2("2", "/dev/x")
check("mshttp_call2 with a wrong address", (content, info["code"], info["error"]), (None, None, 1))
check("ftp port with a wrong address", core._query_miniserver_ftpport({"FullURI": bad}), None)

# Without credentials, IPv6, @ behind the host
split = core._split_url_credentials
for name, func in (("lib", split), ("gateway", gw._split_credentials)):
    check("%s: no credentials" % name, func("http://ms.local:80"), ("http://ms.local:80", None))
    check("%s: empty credentials" % name, func("http://:@ms.local:80"), ("http://ms.local:80", None))
    check("%s: @ in the path" % name, func("http://ms.local/a@b"), ("http://ms.local/a@b", None))
    check("%s: empty" % name, func(""), ("", None))
    check("%s: IPv6" % name, func("https://u:p@[fe80::1]:443")[0], "https://[fe80::1]:443")

server.shutdown()
print("\n%s" % ("OK" if not failures else "%d FAILED" % failures))
sys.exit(1 if failures else 0)
