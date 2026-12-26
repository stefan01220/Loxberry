#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_gateway_login_pause.py - offline test: MQTT Gateway V2 stops sending to a
Miniserver that refuses the login (HTTP 401/403), see issue #1676.

Runs the real send worker functions against a fake send_http() and a fake
clock. Needs neither broker nor Miniserver nor aiomqtt/aiohttp.

Usage: python3 libs/pythonlib/testing/test_gateway_login_pause.py [path/to/mqtt_gateway.py]
"""

import asyncio
import importlib.util
import os
import sys
import tempfile
import types

HERE = os.path.dirname(os.path.abspath(__file__))
GATEWAY = (sys.argv[1] if len(sys.argv) > 1
           else os.path.normpath(os.path.join(HERE, "..", "..", "..", "sbin", "mqtt_gateway.py")))


def load_gateway():
	for name in ("aiomqtt", "aiohttp"):
		try:
			__import__(name)
		except ImportError:
			mod = types.ModuleType(name)
			mod.ClientSession = object
			mod.Client = object
			sys.modules[name] = mod
	os.environ["LBSCONFIG"] = tempfile.mkdtemp()
	saved_argv = sys.argv
	sys.argv = [GATEWAY]
	try:
		spec = importlib.util.spec_from_file_location("mqtt_gateway_under_test", GATEWAY)
		gw = importlib.util.module_from_spec(spec)
		spec.loader.exec_module(gw)
	finally:
		sys.argv = saved_argv
	return gw


gw = load_gateway()
failures = 0
clock = [100000.0]
sent = []       # (vi, value) of every HTTP request
udp = []        # names of all UDP pairs
answer = {}     # vi -> HTTP status, "*" is the default


def check(name, got, expected):
	global failures
	if got == expected:
		print(f"ok   {name}")
	else:
		failures += 1
		print(f"FAIL {name}: expected {expected!r}, got {got!r}")


async def fake_send_http(session, ms, vi, value):
	sent.append((vi, value))
	status = answer.get(vi, answer["*"])
	return status == 200, status


class Clock:
	"""time module for the gateway, monotonic() is under the test's control"""
	def __getattr__(self, name):
		return getattr(Clock.real, name)

	def monotonic(self):
		return clock[0]


Clock.real = gw.time
gw.time = Clock()
gw.send_http = fake_send_http
gw.send_udp_bundled = lambda host, port, pairs: udp.extend(n for n, _ in pairs)
gw.ms_mem_tick = lambda *a, **k: None


def setup(status, use_udp=False):
	gw._fw_reset_state()
	gw._cache.clear()
	# a resend drops everything that is not subscribed
	gw._subscriptions = gw.parse_subscriptions(
		{"Subscriptions": [{"Id": f"vi{i}"} for i in range(20)]})
	gw._latest_seq.clear()
	gw._ms_queues.clear()
	gw._ms_queues["1"] = asyncio.Queue()
	gw._use_http, gw._use_udp = True, use_udp
	gw._reset_delay_ms = 0
	gw._miniservers = {"1": {"fulluri": "http://ms", "headers": {"Authorization": "old"},
	                         "ipaddress": "127.0.0.1", "use_https": False}}
	sent.clear()
	udp.clear()
	answer.clear()
	answer["*"] = status


async def drain():
	"""Work off the queue like ms_worker()"""
	q = gw._ms_queues["1"]
	ev = asyncio.Event()
	for _ in range(3):
		while not q.empty():
			job = q.get_nowait()
			if job["type"] == "reset":
				await gw._process_reset(None, "1", job, ev)
			else:
				await gw._process_sends(None, "1", q, job, ev)
		for _ in range(5):
			await asyncio.sleep(0)   # delayed reset jobs


async def values(*pairs, pulse=False):
	sends, seqs = [], {}
	for vi, value in pairs:
		sends.append((vi, vi, value, ["1"], pulse, pulse))
		seqs[vi] = gw._latest_seq[("1", vi)] = gw._next_seq()
	gw._ms_queues["1"].put_nowait({"type": "sends", "sends": sends, "seqs": seqs,
	                               "received_at": 0.0, "received_ts": ""})
	await drain()


async def after(seconds):
	"""Let time pass, then one round of the housekeeping"""
	clock[0] += seconds
	gw.fw_flush_deferred(clock[0])
	await drain()


async def main():
	many = [(f"vi{i}", "1") for i in range(20)]

	setup(401)
	await values(*many)
	await values(*many)
	check("401: one request instead of 40", len(sent), 1)
	check("401: the WebUI shows the status for values that wait",
	      gw._cache["vi7"]["per_ms"]["1"]["http"]["http_status"], 401)
	times = []
	for second in range(20, 4000, 20):
		n = len(sent)
		await after(20)
		if len(sent) > n:
			times.append(second)
	check("401: tries after 1, 2, 4, 8 and then every 15 min",
	      times, [60, 180, 420, 900, 1800, 2700, 3600])
	check("401: one notification only", [e["kind"] for e in gw._notify_events], ["login"])
	for lang in ("de", "en"):
		severity, text = gw.notify_message(gw._notify_events, {}, lang)
		check(f"notification ({lang})", (severity, "401" in text), (3, True))

	await values(("vi0", "2"), ("vi0", "3"))
	answer["*"] = 200
	sent.clear()
	await after(900)
	check("accepted again: every value once, the newest one", sorted(sent),
	      sorted([("vi0", "3")] + many[1:]))
	answer["*"] = 401
	await values(("vi0", "4"))
	answer["*"] = 200
	sent.clear()
	await after(60)
	check("the pause starts at 60 s again", sent, [("vi0", "4")])

	setup(401)
	await values(*many)
	answer["*"] = 200
	sent.clear()
	new = {"1": dict(gw._miniservers["1"])}
	gw.login_config_changed(gw._miniservers, new)
	await after(1)
	check("config saved without new credentials: still paused", sent, [])
	new["1"]["headers"] = {"Authorization": "new"}
	gw.login_config_changed(gw._miniservers, new)
	await after(1)
	check("new credentials: sent at once", len(sent), 20)

	setup(401)
	await values(*many)
	answer["*"] = 200
	await gw._process_resend({"type": "resend", "vi_name": "vi3"})
	await drain()
	check("resend by hand ends the pause", ("vi3", "1") in sent[1:], True)

	setup(401)
	await values(*many)
	n = len(sent)
	await gw._process_resend({"type": "resend", "vi_name": None})
	await drain()
	check("'reconnect' with a wrong password: one more request", len(sent) - n, 1)

	setup(200)
	answer["taster"] = 401
	await values(("state", "1"))
	await values(("taster", "1"), pulse=True)
	await values(("taster", "1"), pulse=True)
	answer["*"] = answer["taster"] = 200
	sent.clear()
	await after(60)
	check("a pulse is not sent late", sent, [])

	setup(200)
	await values(("taster", "1"), pulse=True)
	check("pulse with reset", sent, [("taster", "1"), ("taster", "0")])
	setup(200)
	real = gw.send_http

	async def only_zero_refused(session, ms, vi, value):
		await real(session, ms, vi, value)
		return (False, 401) if value == "0" else (True, 200)
	gw.send_http = only_zero_refused
	await values(("taster", "1"), pulse=True)
	gw.send_http = real
	sent.clear()
	await after(60)
	check("the 0 after a pulse follows after the pause", sent, [("taster", "0")])

	setup(401, use_udp=True)
	await values(("a", "1"), ("b", "1"))
	check("UDP does not wait for the HTTP login", (len(sent), udp), (1, ["a", "b"]))
	await after(60)
	check("UDP is not sent twice", udp, ["a", "b"])
	await values(("a", "2"))
	await values(("a", "2"))
	answer["*"] = 200
	sent.clear()
	await after(120)
	check("with UDP: HTTP gets the latest values after the pause",
	      (sorted(sent), udp), ([("a", "2"), ("b", "1")], ["a", "b", "a"]))

	for status in (503, None):
		setup(401)
		await values(("a", "1"), ("b", "1"), ("c", "1"))
		answer["*"] = status
		sent.clear()
		await after(60)
		check(f"Miniserver restarts ({status}): one try, the values keep waiting", len(sent), 1)
		answer["*"] = 200
		sent.clear()
		await after(60)
		check(f"Miniserver restarts ({status}): all values arrive", len(sent), 3)

	setup(200)
	answer["locked"] = 403
	for i in range(30):
		await values(("locked", str(i)), ("free", str(i)))
	check("one input without rights (403) does not pause the others",
	      len([1 for vi, _ in sent if vi == "free"]), 30)
	setup(200)
	answer["locked"] = 403
	for i in range(30):
		await values(("locked", str(i)))
	await values(("free", "1"))
	check("nor when it is sent alone many times", sent[-1], ("free", "1"))

	setup(200)
	await values(("free", "1"))
	answer.update({f"locked{i}": 403 for i in range(8)})
	await values(*[(f"locked{i}", "1") for i in range(8)])
	await values(("free", "2"))
	check("many inputs without rights do not pause one that works", sent[-1], ("free", "2"))
	setup(200)
	await values(*many)
	answer["*"] = 403
	sent.clear()
	await values(*[(vi, "2") for vi, _ in many])
	check("403 for inputs that worked before: pause after 5", len(sent), 5)

	setup(403)
	await values(*many)
	check("403 for all: pause after 5 different inputs", len(sent), 5)

	await after(60)
	check("403 for all: the next try asks 5 other inputs",
	      (len(sent), len(set(sent))), (10, 10))
	await after(60)
	check("403 for all: the pause doubles", len(sent), 10)

	# Inputs without rights come first, before a permitted one is tried.
	setup(200)
	answer.update({f"locked{i}": 403 for i in range(9)})
	await values(*[(f"locked{i}", "1") for i in range(9)], ("free", "1"))
	check("9 inputs without rights first: pause", ("free", "1") in sent, False)
	await after(60)
	check("9 inputs without rights first: one pause only", ("free", "1") in sent, True)

	setup(200)
	lost = [f"vi{i}" for i in range(6)]
	await values(*many)
	answer.update({vi: 403 for vi in lost})
	await values(*[(vi, "2") for vi in lost], ("free", "1"))
	await after(60)
	check("6 inputs lose their rights: the others arrive after one pause", ("free", "1") in sent, True)
	await values(*[(vi, "3") for vi in lost], ("free", "2"))
	check("6 inputs lose their rights: no second pause", sent[-1], ("free", "2"))

	setup(401)
	await values(*many)
	answer["*"] = 403
	sent.clear()
	await after(60)
	await after(120)
	check("403 after a 401 is the lock: one request per pause", len(sent), 2)

	# The first refused values of each run of 5 must not get lost.
	for use_udp in (False, True):
		for pauses in (1, 3):
			setup(403, use_udp=use_udp)
			await values(*many)
			for i in range(1, pauses):
				await after(900)
			answer["*"] = 200
			sent.clear()
			await after(900)
			await after(1)
			check(f"403 for all, over after {pauses} pause(s): all values arrive (UDP {use_udp})",
			      sorted(sent), sorted(many))
	setup(403)
	await values(*many)
	answer.update({"vi5": 403, "vi6": 403, "*": 200})
	await after(60)
	sent.clear()
	await after(1)
	await after(1)
	await after(1)
	check("inputs without rights get one more try, not more", sorted(sent), [("vi5", "1"), ("vi6", "1")])
	for lang, word in (("de", "Rechte"), ("en", "rights")):
		check(f"the notification mentions the rights ({lang})",
		      word in gw.notify_message(gw._notify_events, {}, lang)[1], True)

	setup(401)
	await values(("locked", "1"), ("free", "1"))
	answer.update({"locked": 403, "*": 200})
	await after(60)
	check("after a 401 a single 403 pauses again", sent[-1], ("locked", "1"))
	await after(120)
	check("but the next try uses another input", ("free", "1") in sent, True)

	setup(401)
	sends = [("door", "door", "open", ["1"], True, False)]
	gw._ms_queues["1"].put_nowait({"type": "sends", "sends": sends,
	                               "seqs": {"door": gw._next_seq()}})
	await drain()
	answer["*"] = 200
	clock[0] += 60
	gw._ms_queues["1"].put_nowait({"type": "sends", "seqs": {"door": gw._next_seq()},
	                               "sends": [("door", "door", "close", ["1"], True, False)]})
	await drain()
	await after(1)
	check("a waiting value never follows a newer one", sent[-1], ("door", "close"))

	for use_udp in (False, True):
		# The newer value is already in the queue when the waiting one is put there.
		setup(401, use_udp=use_udp)
		noncached = not use_udp
		for value in ("open", "close"):
			gw._latest_seq[("1", "door")] = seq = gw._next_seq()
			gw._ms_queues["1"].put_nowait({"type": "sends", "seqs": {"door": seq},
			                               "sends": [("door", "door", value, ["1"], noncached, False)]})
			if value == "open":
				await drain()
				answer["*"] = 200
				clock[0] += 60
		gw.fw_flush_deferred(clock[0])
		await drain()
		check(f"nor one that is still in the queue (UDP {use_udp})", sent[-1], ("door", "close"))

	setup(401)
	await values(("broken", "1"), ("free", "1"))
	answer.update({"broken": 500, "*": 200})
	await after(60)
	await after(60)
	check("one input that always fails does not hold back the others", ("free", "1") in sent, True)

	for broken in ("a", "b", "c"):
		setup(401)
		await values(("a", "1"), ("b", "1"), ("c", "1"))
		answer["*"] = 503
		for _ in range(4):
			await after(60)
		answer.update({broken: 500, "*": 200})
		sent.clear()
		for _ in range(3):
			await after(60)
		check(f"nor when all have failed before ({broken})",
		      sorted({vi for vi, _ in sent} | {broken}), ["a", "b", "c"])

	setup(429)
	await values(*many)
	check("429 is handled as before", (len(sent), gw._guard("1").login_fails), (1, 0))


asyncio.run(main())
print("FAILED" if failures else "All tests passed", failures or "")
sys.exit(1 if failures else 0)
