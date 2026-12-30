#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_io.py - Offline test for loxberry.io: Miniserver answers as text and as
file, and MQTT messages of a script that ends right after sending.

A local HTTP server plays the Miniserver and a small TCP server the MQTT
broker. Needs the Python packages requests and paho-mqtt; the part of a
missing package is skipped.

Usage: python3 libs/pythonlib/testing/test_io.py
"""

import http.server
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
LIBDIR = os.path.dirname(HERE)
sys.path.insert(0, LIBDIR)

HOME = tempfile.mkdtemp()
os.environ["LBHOMEDIR"] = HOME
os.makedirs(os.path.join(HOME, "config", "system"))

XML = '<?xml version="1.0" encoding="utf-8"?>\n<LL control="x" value="Küche 21.5°" Code="200"/>'
BINARY = bytes(range(256)) * 4
ANSWERS = {
    "/utf8": ("text/xml", XML.encode("utf-8")),
    "/utf8charset": ("text/xml; charset=utf-8", XML.encode("utf-8")),
    "/latin1": ("text/xml", XML.encode("latin-1")),
    "/latin1charset": ("text/xml; charset=iso-8859-1", XML.encode("latin-1")),
    "/binary": ("application/octet-stream", BINARY),
}

failures = 0


def check(name, got, expected):
    global failures
    if got == expected:
        print("ok   %s" % name)
    else:
        failures += 1
        print("FAIL %s: expected %.200r, got %.200r" % (name, expected, got))


def have(module):
    try:
        __import__(module)
        return True
    except ImportError:
        print("skip %s is not installed" % module)
        return False


class Miniserver(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ctype, body = ANSWERS[self.path]
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def write_config(httpport, mqttport):
    with open(os.path.join(HOME, "config", "system", "general.json"), "w") as fh:
        json.dump({
            "Base": {"Lang": "en"},
            "Miniserver": {"1": {"Name": "MS", "Ipaddress": "127.0.0.1", "Port": httpport,
                                 "Admin": "a", "Pass": "b", "Credentials": "a:b"}},
            "Mqtt": {"Brokerhost": "127.0.0.1", "Brokerport": str(mqttport),
                     "Brokeruser": "u", "Brokerpass": "p"},
        }, fh)


def test_http():
    from loxberry import io
    for path in ("/utf8", "/utf8charset", "/latin1", "/latin1charset"):
        value, code, raw = io.mshttp_call(1, path)
        check("mshttp_call %s" % path, (value, code, raw), ("Küche 21.5°", "200", XML))
        content, info = io.mshttp_call2(1, path)
        check("mshttp_call2 %s" % path, (content, info["error"]), (XML, 0))
    for path in ("/utf8", "/latin1", "/binary"):
        filename = os.path.join(HOME, "download")
        _content, info = io.mshttp_call2(1, path, filename=filename)
        with open(filename, "rb") as fh:
            check("mshttp_call2 file %s" % path, (fh.read(), info["error"]), (ANSWERS[path][1], 0))


def broker(server, payloads, returncode):
    """Accept one client and collect the payloads of its messages. Reads late,
    like a busy broker: what the client has thrown away by then is missing."""
    conn, _addr = server.accept()
    # The first message can arrive together with the login: keep what follows it
    data = conn.recv(1024)
    data = data[2 + data[1]:]
    conn.sendall(bytes([0x20, 2, 0, returncode]))
    if returncode:
        conn.close()
        return
    time.sleep(0.3)
    try:
        while True:
            chunk = conn.recv(65536)
            if not chunk:
                break
            data += chunk
    except OSError:
        pass
    conn.close()
    while len(data) >= 2:                   # the test messages are < 128 bytes
        kind, length = data[0] >> 4, data[1]
        if kind == 3:
            topiclen = data[2] * 256 + data[3]
            payloads.append(data[4 + topiclen:2 + length].decode())
        data = data[2 + length:]


def python(code):
    """Run the code in a script of its own and return the words it prints."""
    return subprocess.run([sys.executable, "-c", "from loxberry import io\n" + code],
                          env=dict(os.environ, PYTHONPATH=LIBDIR), timeout=30,
                          stdout=subprocess.PIPE).stdout.decode().split()


def run_script(server, code, returncode=0):
    payloads = []
    thread = threading.Thread(target=broker, args=(server, payloads, returncode), daemon=True)
    thread.start()
    start = time.monotonic()
    out = python(code)
    duration = time.monotonic() - start
    thread.join(10)
    return payloads, out, duration


def test_mqtt(server):
    payloads, out, _d = run_script(server, "print(io.mqtt_set('a/b', 'one'))")
    check("one message, then the script ends", (payloads, out), (["one"], ["a/b"]))

    payloads, _out, _d = run_script(server, "for i in range(500): io.mqtt_publish('a/b', i)")
    check("500 messages, then the script ends", payloads, [str(i) for i in range(500)])

    payloads, _out, _d = run_script(server, "io.mqtt_retain('a/b', 'x')\nraise SystemExit(1)")
    check("script ends with an exit code", payloads, ["x"])

    _p, _out, duration = run_script(server, "io.mqtt_set('a/b', 'x')", returncode=5)
    check("login refused: the script still ends", duration < 10, True)

    server.close()
    out = python("print(io.mqtt_set('a/b', 1))")
    check("no broker: None", out, ["None"])


def main():
    http_server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Miniserver)
    threading.Thread(target=http_server.serve_forever, daemon=True).start()
    mqtt_server = socket.create_server(("127.0.0.1", 0))
    write_config(http_server.server_address[1], mqtt_server.getsockname()[1])

    if have("requests"):
        test_http()
    if have("paho.mqtt.client"):
        test_mqtt(mqtt_server)

    print("\n%s" % ("%d FAILED" % failures if failures else "all passed"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
