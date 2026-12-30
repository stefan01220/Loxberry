#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_gateway_token.py - offline test: MQTT Gateway V2 with token authentication
(Authmethod "token" in general.json), see issue #1211.

Runs the real send worker functions and the real loxberry.auth against a fake
Miniserver in this process. It checks every signature, accepts every key once
only and counts refused logins, because these lock out the LoxBerry. Needs
neither broker nor Miniserver nor aiomqtt/aiohttp.

Usage: python3 libs/pythonlib/testing/test_gateway_token.py [path/to/mqtt_gateway.py]
"""

import asyncio
import base64
import contextlib
import hashlib
import hmac
import importlib.util
import io
import json
import os
import re
import sys
import tempfile
import threading
import types
from urllib.parse import unquote

HERE = os.path.dirname(os.path.abspath(__file__))
GATEWAY = (sys.argv[1] if len(sys.argv) > 1
           else os.path.normpath(os.path.join(HERE, "..", "..", "..", "sbin", "mqtt_gateway.py")))
HOME = tempfile.mkdtemp(prefix="gwtokentest_")
CONFIG = os.path.join(HOME, "config", "system")
STORE = os.path.join(HOME, "data", "system", "tokens.json")
os.makedirs(CONFIG)
os.makedirs(os.path.dirname(STORE))
os.environ["LBHOMEDIR"] = HOME
os.environ["LBSCONFIG"] = CONFIG

try:
	import fcntl  # noqa: F401
except ImportError:   # Windows: the library locks the token store with it
	sys.modules["fcntl"] = types.SimpleNamespace(
		flock=lambda *a: None, LOCK_SH=1, LOCK_EX=2, LOCK_NB=4, LOCK_UN=8)

for name in ("aiomqtt", "aiohttp"):
	try:
		__import__(name)
	except ImportError:
		mod = types.ModuleType(name)
		mod.ClientSession = object
		mod.Client = object
		mod.ClientTimeout = lambda **kw: kw
		sys.modules[name] = mod

saved_argv, sys.argv = sys.argv, [GATEWAY]
spec = importlib.util.spec_from_file_location("mqtt_gateway_under_test", GATEWAY)
gw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gw)
sys.argv = saved_argv

sys.path.insert(0, os.path.dirname(HERE))
from loxberry import auth, system  # noqa: E402

DAY = 86400
failures = 0
clock = [100000.0]
log = []         # (level, text) of every log line, debug included
secrets = set()  # nothing of this may ever be in the log


def check(name, got, expected):
	global failures
	if got == expected:
		print(f"ok   {name}")
	else:
		failures += 1
		print(f"FAIL {name}: expected {expected!r}, got {got!r}")


class Clock:
	"""time module for the gateway, monotonic() is under the test's control"""
	def __getattr__(self, name):
		return getattr(Clock.real, name)

	def monotonic(self):
		return clock[0]


Clock.real = gw.time
gw.time = Clock()
gw._log = lambda level, levelname, msg: log.append((level, msg))
gw._loglevel = 7
gw.ms_mem_tick = lambda *a, **k: None


class Miniserver:
	"""Answers like a Miniserver: one-time keys, tokens, Basic Auth."""

	def __init__(self, serial="AA:BB:CC:00:11:22"):
		self.serial = serial
		self.password = "geheim-1"
		self.firmware = "17.1.7.3"
		self.lifetime = 90 * DAY
		self.rights = 1924
		self.tokens = set()
		self.accept_tokens = True
		self.key = None          # only the latest key counts, and only once
		self.count = 0
		# part of the path -> exception or (status, body, headers); with a fourth
		# element the answer does not apply to requests with Basic Auth
		self.special = {}
		self.txp = 1000
		self.reset()

	def reset(self):
		self.requests = []       # (kind, path, "token" | "basic" | None)
		self.refused = 0         # failed logins

	def of(self, kind, how=None):
		return [r for r in self.requests if r[0] == kind and how in (None, r[2])]

	def sign(self, text):
		key, self.key = self.key, None
		if key is None:
			return "no key"
		return hmac.new(bytes.fromhex(key), text.encode(), hashlib.sha256).hexdigest()

	def new_token(self):
		self.count += 1
		token = f"{self.serial[-2:]}token{self.count:04d}"
		secrets.add(token)
		self.tokens.add(token)
		return {"token": token, "validUntil": system.epoch2lox() + self.lifetime,
		        "tokenRights": self.rights}

	def refuse(self):
		self.refused += 1
		return 401, "<html>401</html>", {}

	def handle(self, url, headers=None):
		path = "/" + url.split("://", 1)[1].partition("/")[2]
		plain, _, query = path.partition("?")
		args = dict(p.split("=", 1) for p in query.split("&") if p)
		kind = next((k for k in ("cfg/api", "getkey2", "gettoken", "refreshjwt", "lan/txp", "sps/io")
		             if k in plain), "other")
		authorization = (headers or {}).get("Authorization")
		how = "token" if "autht" in args else "basic" if authorization else None
		self.requests.append((kind, path, how))
		if "autht" in args:
			secrets.add(args["autht"])
		if kind in ("gettoken", "refreshjwt"):
			secrets.add(plain.split("/")[4])
		for part, answer in self.special.items():
			if part in path and (not isinstance(answer, tuple) or how != "basic" or len(answer) < 4):
				if isinstance(answer, Exception):
					raise answer
				return answer[:3]

		def ll(value):
			return 200, json.dumps({"LL": {"control": "x", "code": "200", "value": value}}), {}

		if kind == "cfg/api":
			return ll("{'snr': '%s', 'version':'%s'}" % (self.serial, self.firmware))
		if kind == "getkey2":
			self.key = hashlib.sha256(f"{self.serial}{len(self.requests)}".encode()).hexdigest()
			secrets.add(self.key)
			return ll({"key": self.key, "salt": "41B0A8F1", "hashAlg": "SHA256"})
		if kind == "gettoken":
			pwhash = hashlib.sha256(f"{self.password}:41B0A8F1".encode()).hexdigest().upper()
			if plain.split("/")[4] != self.sign(f"lox berry:{pwhash}"):
				return self.refuse()
			return ll(self.new_token())
		if kind == "refreshjwt":
			if args["autht"] not in self.tokens or plain.split("/")[4] != self.sign(args["autht"]):
				return self.refuse()
			return ll(self.new_token())

		if how == "token":
			good = self.accept_tokens and unquote(args["user"]) == "lox berry" and self.key and \
				args["autht"] in [hmac.new(bytes.fromhex(self.key), t.encode(), hashlib.sha256).hexdigest()
				                  for t in self.tokens]
			self.key = None
		else:
			good = authorization == "Basic " + base64.b64encode(
				f"lox berry:{self.password}".encode()).decode()
		if not good:
			return self.refuse()
		value = self.txp if kind == "lan/txp" else plain.rsplit("/", 1)[1]
		return 200, f'<LL control="{plain[1:]}" value="{value}" Code="200"/>', {}


ms1, ms2 = Miniserver(), Miniserver("AA:BB:CC:00:11:33")
hosts = {"192.0.2.10:80": ms1, "192.0.2.11:80": ms2}


def handle(url, headers=None):
	return hosts[url.split("/")[2]].handle(url, headers)


class Response:
	def __init__(self, status, body, headers):
		self.status, self.body, self.headers = status, body, headers

	async def text(self, errors="strict"):
		return self.body


class Session:
	"""aiohttp.ClientSession of the gateway"""
	@contextlib.asynccontextmanager
	async def get(self, url, headers=None, timeout=None, ssl=None):
		await asyncio.sleep(0)
		answer = handle(url, headers)
		await asyncio.sleep(0)
		yield Response(*answer)


def transport(url, **opts):
	"""HTTP of loxberry.auth"""
	check.main_thread_used |= threading.current_thread() is threading.main_thread()
	try:
		status, body, _ = handle(url)
	except Exception as exc:
		return None, None, str(exc)
	return status, body, str(status)


check.main_thread_used = False
auth.transport = transport
auth.store_file = STORE


def configure(method1="token", method2="basicauth", password="geheim-1", host1="192.0.2.10"):
	"""Save general.json and reload it like config_watcher()"""
	miniservers = {}
	for no, host, method in (("1", host1, method1), ("2", "192.0.2.11", method2)):
		miniservers[no] = {
			"Name": f"MS {no}", "Ipaddress": host, "Port": "80", "Porthttps": "443",
			"Preferhttps": "0", "Admin": "lox%20berry", "Pass": password,
			"Admin_raw": "lox berry", "Pass_raw": password,
			"Credentials": f"lox%20berry:{password}", "Credentials_raw": f"lox berry:{password}",
			"Fulluri": f"http://lox%20berry:{password}@{host}:80"}
		if method is not None:
			miniservers[no]["Authmethod"] = method
	secrets.update((password, base64.b64encode(f"lox berry:{password}".encode()).decode()))
	general = {"Base": {"Lang": "en"}, "Miniserver": miniservers}
	with open(os.path.join(CONFIG, "general.json"), "w", encoding="utf-8") as fh:
		json.dump(general, fh)
	new = gw.parse_miniservers(general)
	gw.login_config_changed(gw._miniservers, new)
	gw._miniservers = new


def restart():
	"""The gateway starts again, tokens.json stays"""
	getattr(gw, "_token_logins", {}).clear()
	auth._cache_clear()


def setup(keep_store=False, **config):
	gw._fw_reset_state()
	gw._cache.clear()
	gw._ms_queues.clear()
	gw._ms_queues.update({"1": asyncio.Queue(), "2": asyncio.Queue()})
	gw._subscriptions = gw.parse_subscriptions(
		{"Subscriptions": [{"Id": f"vi{i}"} for i in range(50)]})
	gw._use_http, gw._use_udp = True, False
	gw._miniservers = {}
	gw._ms_mem.clear()
	for path in (STORE, STORE + ".pause"):
		if not keep_store and os.path.exists(path):
			os.remove(path)
	ms1.__init__(ms1.serial)
	ms2.__init__(ms2.serial)
	configure(**config)
	restart()
	log.clear()


async def drain(ms_id="1"):
	q = gw._ms_queues[ms_id]
	while not q.empty():
		await gw._process_sends(Session(), ms_id, q, q.get_nowait(), asyncio.Event())


async def values(*pairs, ms_id="1"):
	sends, seqs = [], {}
	for vi, value in pairs:
		sends.append((vi, vi, value, [ms_id], False, False))
		seqs[vi] = gw._latest_seq[(ms_id, vi)] = gw._next_seq()
	gw._ms_queues[ms_id].put_nowait({"type": "sends", "sends": sends, "seqs": seqs,
	                                 "received_at": 0.0, "received_ts": ""})
	await drain(ms_id)


async def after(seconds):
	clock[0] += seconds
	gw.fw_flush_deferred(clock[0])
	await drain()


def status(vi, ms_id="1"):
	return gw._cache[vi]["per_ms"][ms_id]["http"]["http_status"]


def logged(text):
	return len([1 for _, msg in log if text in msg])


def stored():
	with open(STORE, encoding="utf-8") as fh:
		return json.load(fh)[ms1.serial]["users"]["lox berry"]


def change_store(**fields):
	"""Another program changes tokens.json"""
	with open(STORE, encoding="utf-8") as fh:
		data = json.load(fh)
	data[ms1.serial]["users"]["lox berry"].update(fields)
	with open(STORE, "w", encoding="utf-8") as fh:
		json.dump(data, fh)


async def main():
	many = [(f"vi{i}", "1") for i in range(50)]

	# --- Basic Auth stays as it was
	for method in (None, "basicauth"):
		setup(method1=method)
		await values(*many)
		check(f"Authmethod {method}: only the values, all with Basic Auth",
		      (len(ms1.requests), len(ms1.of("sps/io", "basic"))), (50, 50))
		check(f"Authmethod {method}: address without anything added",
		      ms1.requests[0][1], "/dev/sps/io/vi0/1")
		check(f"Authmethod {method}: no token file", os.path.exists(STORE), False)

	# --- the normal case
	setup()
	await values(*many)
	check("token: all values arrive", len([1 for vi, _ in many if status(vi) == 200]), 50)
	check("token: one token for 50 values", len(ms1.of("gettoken")), 1)
	check("token: one key per value", len(ms1.of("getkey2")), 51)
	check("token: every value signed, none with the password",
	      (len(ms1.of("sps/io", "token")), len([1 for r in ms1.requests if r[2] == "basic"])), (50, 0))
	check("token: no refused login", ms1.refused, 0)
	check("token: the blocking library never runs in the event loop", check.main_thread_used, False)

	# --- the gateway starts again
	restart()
	ms1.reset()
	await values(("vi0", "2"), ("vi1", "2"))
	check("restart: the stored token is used", (len(ms1.of("gettoken")), len(ms1.of("sps/io", "token"))), (0, 2))

	# --- restart check in parallel: a key must not be used up by the other request
	ms1.reset()
	await asyncio.gather(values(*[(vi, "3") for vi, _ in many]),
	                     *[gw.ms_reboot_check(Session(), "1") for _ in range(5)])
	check("values and restart check at the same time: no refused login",
	      (ms1.refused, len(ms1.of("sps/io")), len(ms1.of("lan/txp", "token"))), (0, 50, 5))
	ms1.txp = 5
	await gw.ms_reboot_check(Session(), "1")
	check("restart check works with the token", logged("Miniserver restart detected"), 1)

	# --- renewal before the end
	setup()
	ms1.lifetime = 10 * DAY
	await values(("vi0", "1"))
	old = stored()["token"]
	change_store(validUntil=system.epoch2lox() + 3 * DAY)
	ms1.lifetime = 90 * DAY
	ms1.reset()
	await values(("vi0", "2"))
	check("renewal: not looked for with every value", len(ms1.requests), 2)
	clock[0] += 4 * DAY
	await values(("vi0", "3"), ("vi1", "3"), ("vi2", "3"))
	check("renewal: once, without the password",
	      (len(ms1.of("refreshjwt")), len(ms1.of("gettoken")), ms1.refused), (1, 0, 0))
	check("renewal: all values arrive", [status(f"vi{i}") for i in range(3)], [200] * 3)
	check("renewal: the new token is stored", stored()["token"] != old, True)

	setup()
	ms1.lifetime = 3 * DAY
	ms1.special["refreshjwt"] = (500, "", {})
	await values(("vi0", "1"))
	restart()
	ms1.reset()
	await values(*[(vi, "2") for vi, _ in many])
	check("renewal not possible: the present token stays in use",
	      (len(ms1.of("sps/io", "token")), len(ms1.of("refreshjwt")), len(ms1.of("gettoken"))), (50, 1, 0))
	clock[0] += 3601
	await values(("vi0", "3"), ("vi1", "3"))
	check("renewal not possible: next try after an hour", len(ms1.of("refreshjwt")), 2)

	setup()
	await values(("vi0", "1"))
	change_store(validUntil=system.epoch2lox() - 10)
	restart()
	ms1.reset()
	await values(("vi0", "2"), ("vi1", "2"))
	check("expired token: a new one without trying the old one",
	      (len(ms1.of("gettoken")), ms1.refused, status("vi1")), (1, 0, 200))

	setup()
	ms1.lifetime = -400 * DAY
	await values(*many)
	check("wrong clock, new token looks expired: still one token only",
	      (len(ms1.of("gettoken")), len(ms1.of("sps/io", "token"))), (1, 50))

	# --- the token is refused
	setup()
	await values(("vi0", "1"))
	ms1.tokens.clear()
	ms1.reset()
	await values(*[(vi, "2") for vi, _ in many])
	check("token revoked: one new token, one refused login",
	      (len(ms1.of("gettoken")), ms1.refused), (1, 1))
	check("token revoked: all values arrive, no pause",
	      (len([1 for vi, _ in many if status(vi) == 200]), gw._guard("1").login_fails), (50, 0))

	setup()
	await values(("vi0", "1"))
	ms1.tokens.clear()
	other = ms1.new_token()
	change_store(token=other["token"], validUntil=other["validUntil"])
	ms1.reset()
	await values(("vi0", "2"))
	check("another program has a newer token: that one is used",
	      (len(ms1.of("gettoken")), ms1.refused, status("vi0")), (0, 1, 200))

	setup()
	await values(("vi0", "1"))
	ms1.accept_tokens = False
	ms1.reset()
	await values(*[(vi, "2") for vi, _ in many])
	check("no token accepted: one new token, then the guard pauses HTTP",
	      (len(ms1.of("gettoken")), len(ms1.of("sps/io")), gw._guard("1").paused(clock[0])), (1, 2, True))
	check("no token accepted: never Basic Auth", ms1.of("sps/io", "basic"), [])
	ms1.reset()
	times = []
	for second in range(20, 2000, 20):
		n = len(ms1.of("sps/io"))
		await after(20)
		if len(ms1.of("sps/io")) > n:
			times.append(second)
	check("no token accepted: tries only when the guard allows them", times, [60, 180, 420, 900, 1800])
	check("no token accepted: one refused login per try", ms1.refused, 5)
	ms1.accept_tokens = True
	await after(900)
	check("token accepted again: all values arrive",
	      len([1 for vi, _ in many if status(vi) == 200]), 50)

	# --- wrong password
	setup()
	ms1.password = "geheim-2"
	await values(*many)
	check("wrong password: one refused login, then the pause",
	      (ms1.refused, len(ms1.of("sps/io")), gw._guard("1").login_status), (1, 0, 401))
	await gw.ms_reboot_check(Session(), "1")
	check("wrong password: no restart check during the pause", ms1.of("lan/txp"), [])
	await after(60)
	check("wrong password: one more after the pause", ms1.refused, 2)
	configure(password="geheim-2")
	await after(1)
	check("new password in general.json: all values arrive at once",
	      (ms1.refused, len(ms1.of("sps/io", "token"))), (2, 50))

	# --- the Miniserver has no token for us
	for name, change, wait in (
			("firmware too old", {"firmware": "10.3.11.27"}, 3600),
			("missing right", {"rights": 4}, 86400),
			("token service answers 500", {"special": {"gettoken": (500, "", {})}}, 900),
			("token service answers nonsense", {"special": {"gettoken": (200, "<html>", {})}}, 900),
			("key service answers 404", {"special": {"getkey2": (404, "", {})}}, 900)):
		setup()
		for key, value in change.items():
			setattr(ms1, key, value)
		await values(*many)
		check(f"{name}: all values arrive with Basic Auth", len(ms1.of("sps/io", "basic")), 50)
		check(f"{name}: said once in the log", logged("using user and password (Basic Auth)"), 1)
		check(f"{name}: no input marked as missing",
		      [vi for vi, st in gw._guard("1").vis.items() if st["state"] != "ok"], [])
		n = len(ms1.of("cfg/api"))
		clock[0] += wait - 5
		await values(("vi0", "2"))
		early = len(ms1.of("cfg/api")) - n
		ms1.firmware, ms1.rights, ms1.special = "17.1.7.3", 1924, {}
		clock[0] += 10
		await values(("vi0", "3"))
		check(f"{name}: next try after {wait // 60} min, then with the token",
		      (early, len(ms1.of("sps/io", "token"))), (0, 1))

	setup()
	await values(("vi0", "1"))
	ms1.special["getkey2"] = (404, "", {})
	await values(("vi0", "2"))
	check("404 for the key of a stored token is not a 404 of the input",
	      (gw._guard("1").vis["vi0"]["state"], status("vi0"), logged("(Basic Auth)")), ("ok", 200, 1))

	setup()
	ms1.firmware = "10.3.11.27"
	await asyncio.gather(values(("vi0", "1")), gw.ms_reboot_check(Session(), "1"))
	check("no usable token, two requests at the same time: asked and said once",
	      (len(ms1.of("cfg/api")), logged("(Basic Auth)")), (1, 1))

	# --- the Miniserver does not answer
	setup()
	for part in ("cfg/api", "gettoken"):
		ms1.special = {part: TimeoutError("timed out")}
		ms1.reset()
		await values(("vi0", part))
		check(f"no answer from {part}: like no connection, no Basic Auth",
		      (status("vi0"), ms1.of("sps/io")), (None, []))
	ms1.special = {}
	ms1.reset()
	await values(("vi0", "2"))
	check("the Miniserver is back: sent with the token", len(ms1.of("sps/io", "token")), 1)
	ms1.special = {"sps/io": OSError("cannot connect to http://192.0.2.10/dev/sps/io/x?autht=0badc0de&user=x")}
	await values(("vi0", "3"))
	check("connection lost: no status, the token stays", (status("vi0"), len(ms1.of("gettoken"))), (None, 1))
	check("connection lost: the hash is cut out of the error text",
	      (logged("0badc0de"), logged("HTTP failed: vi0 (cannot connect")), (0, 1))

	# --- other answers go to the guard as before
	setup()
	ms1.special["sps/io/vi1/"] = (404, "", {})
	await values(("vi0", "1"), ("vi1", "1"))
	check("404 of an input: marked as missing",
	      [gw._guard("1").vis[v]["state"] for v in ("vi0", "vi1")], ["ok", "missing"])
	for part in ("getkey2", "sps/io"):
		setup()
		await values(("vi0", "1"))
		ms1.special[part] = (429, "", {"Retry-After": "33"})
		await values(("vi0", "2"))
		check(f"429 from {part}: pause with its Retry-After",
		      (gw._guard("1").pause_until > clock[0], logged("Retry-After 33 s")), (True, 1))
	setup()
	await values(("vi0", "1"))
	ms1.special["sps/io"] = (200, '<LL control="x" value="" Code="401"/>', {})
	await values(("vi0", "2"))
	check("401 only in the answer text counts as refused", status("vi0"), 401)

	# --- locked before there is a token: the password must not be sent either
	for code in (403, 429):
		for part in ("cfg/api", "getkey2", "gettoken"):
			setup()
			ms1.special = {part: (code, "", {}), "sps/io": (code, "", {})}
			await values(*many)
			check(f"{code} from {part}, no token yet: no Basic Auth",
			      (len([1 for r in ms1.requests if r[2] == "basic"]), status("vi0")), (0, code))
			check(f"{code} from {part}, no token yet: HTTP is paused",
			      (gw._guard("1").paused(clock[0]), len(ms1.of("cfg/api")) < 10), (True, True))
			ms1.special = {}
			ms1.reset()
			await after(max(0, gw._guard("1").pause_until - clock[0]) + 1)
			await after(120)
			check(f"{code} from {part}, no token yet: afterwards with the token",
			      (len(ms1.of("sps/io", "token")) > 0, len(ms1.of("sps/io", "basic"))), (True, 0))

	# --- restart check without the right for it
	setup()
	ms1.special["lan/txp"] = (403, "", {}, "token only")
	await values(("vi0", "1"))
	for _ in range(3):
		await gw.ms_reboot_check(Session(), "1")
	check("restart check refused (403): Basic Auth for it, no new token",
	      (len(ms1.of("lan/txp", "token")), len(ms1.of("lan/txp", "basic")), len(ms1.of("gettoken"))), (1, 3, 1))
	check("restart check refused (403): said once", logged("/dev/lan/txp is not allowed"), 1)
	ms1.txp = 5
	await gw.ms_reboot_check(Session(), "1")
	await values(("vi0", "2"))
	check("restart check refused (403): works, values stay with the token",
	      (logged("Miniserver restart detected"), len(ms1.of("sps/io", "token"))), (1, 2))

	# --- switched while the gateway runs
	setup(method1="basicauth")
	await values(("vi0", "1"))
	configure(method1="token")
	await values(("vi0", "2"))
	configure(method1="basicauth")
	await values(("vi0", "3"))
	configure(method1="Token")
	await values(("vi0", "4"))
	check("switched at runtime: basic, token, basic, token",
	      [r[2] for r in ms1.of("sps/io")], ["basic", "token", "basic", "token"])
	check("switched at runtime: the token is kept for later", len(ms1.of("gettoken")), 1)

	# --- the settings change while a token or Basic Auth is in use
	setup()
	ms1.special["gettoken"] = (500, "", {})
	await values(("vi0", "1"))
	ms1.special, ms1.password = {}, "geheim-2"
	configure(password="geheim-2")
	await values(("vi0", "2"))
	check("Basic Auth as a makeshift ends with new credentials",
	      [r[2] for r in ms1.of("sps/io")], ["basic", "token"])
	setup()
	await values(("vi0", "1"))
	configure(host1="192.0.2.11")
	await values(("vi0", "2"))
	first = ms2.refused
	restart()
	await values(("vi0", "3"))
	check("Miniserver exchanged: its own token, also after a restart",
	      (status("vi0"), first, ms2.refused, len(ms2.of("gettoken"))), (200, 1, 1, 1))
	setup()
	ms1.password = "geheim-2"
	await values(("vi0", "1"))
	configure()
	await after(1)
	check("general.json saved without a change: still paused", ms1.refused, 1)

	# --- a Miniserver that hangs must not hold up the other one
	setup()
	release = threading.Event()
	real = auth.transport

	def slow(url, **opts):
		if "192.0.2.10" in url:
			release.wait(20)
		return real(url, **opts)
	auth.transport = slow
	hanging = asyncio.ensure_future(values(("vi0", "1")))
	await asyncio.sleep(0.05)
	await values(*many, ms_id="2")
	check("MS1 hangs while it issues a token: MS2 gets its values",
	      (len(ms2.of("sps/io")), hanging.done()), (50, False))
	release.set()
	await hanging
	auth.transport = real
	check("MS1 continues", status("vi0"), 200)


everything = []


class KeepAll(list):
	"""setup() clears the log, but the check for secrets needs all of it"""
	def append(self, item):
		everything.append(item[1])
		super().append(item)


log = KeepAll()
stderr = io.StringIO()
with contextlib.redirect_stderr(stderr):
	try:
		asyncio.run(main())
	except Exception as exc:
		failures += 1
		print(f"FAIL stopped by {type(exc).__name__}: {exc}")

text = "\n".join(everything) + stderr.getvalue()
check("log: something was logged, with the addresses", len(re.findall("HTTP GET http://192", text)) > 100, True)
check("log: no password, token, key or hash", sorted(s for s in secrets if s in text), [])
check("log: there were secrets to look for", len(secrets) > 200, True)

print()
if failures:
	print(f"{failures} test(s) failed")
	sys.exit(1)
print("All tests passed")
