#!/usr/bin/env node
// MQTT Finder: topics and payloads are shown as text, never as HTML.
// Runs updateTables() from the template with a minimal jQuery stand-in.
// Usage: node libs/perllib/LoxBerry/testing/mqtt_finder_escape.js
'use strict';
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const template = path.join(__dirname, '../../../../templates/system/mqtt-finder.html');
const source = fs.readFileSync(template, 'utf8');
const start = source.search(/^(function escHtml|function updateTables)\(/m);
const code = source.slice(start, source.indexOf('function clearTimer()'));

function render(incoming, expanded) {
	let shown = '';
	const element = (sel) => ({
		is: () => false,
		html: (value) => { if (sel === '#dataContainer') shown = value; }
	});
	const context = {
		$: element, console: { log() {} }, filterSearchString: '', mqttData: incoming,
		msg_maxlen: 80, expandTopicList: expanded || {}, html: ''
	};
	vm.runInNewContext(code + '\nupdateTables();', context);
	return shown;
}
const decode = (s) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
	.replace(/&#39;/g, "'").replace(/&amp;/g, '&');
const field = (html, name) => decode(html.match(new RegExp(`class="${name}"[^>]*>([\\s\\S]*?)</TEXTAREA>`))[1]);

const topic = `dev/<b title="x">'&amp;/state`;
const long = '</TEXTAREA><b>' + 'x'.repeat(100);
for (const [name, payload, expanded] of [
	['short payload', '</TEXTAREA><b>1</b>', {}],
	['long payload', long, {}],
	['long payload, expanded', long, { [topic]: true }]
]) {
	const html = render({ [topic]: { p: payload, t: 1700000000 } }, expanded);
	assert(!/<b[ >]/.test(html), name + ': markup is not interpreted');
	assert.strictEqual((html.match(/<\/TEXTAREA>/g) || []).length, 2, name + ': payload cannot close the field');
	assert.strictEqual(field(html, 'topicdata'), topic, name + ': copied topic is unchanged');
	assert.strictEqual(field(html, 'payloaddata'), payload, name + ': copied payload is unchanged');
	const button = html.match(/data-topic="([^"]*)"/);
	if (payload === long) assert.strictEqual(decode(button[1]), topic, name + ': expand button finds the topic');
}
const plain = render({ 'home/temp': { p: '{"t":21.5,"u":"°C"}', t: 1700000000 } });
assert(plain.includes('>home/temp<') && decode(plain).includes('{"t":21.5,"u":"°C"}'), 'normal values are shown as before');
assert(render({ n: { p: 5, t: 1700000000 } }).includes('>5<'), 'numeric payload');
console.log('mqtt_finder_escape: ok');
