#!/usr/bin/env node
// MQTT Gateway V1, transmission tables: topics and payloads are shown as text,
// never as HTML. Runs the table functions from the template with a minimal
// jQuery stand-in.
// Usage: node libs/perllib/LoxBerry/testing/mqtt_gateway_v1_escape.js
'use strict';
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const template = path.join(__dirname, '../../../../templates/system/mqtt-gateway.html');
const source = fs.readFileSync(template, 'utf8');
const end = source.indexOf('function copyToClipboard(');
// The helper stands directly before the first table function
const before = source.lastIndexOf('function udp_table_skel()', end);
const start = before + source.slice(before).search(/function (escHtml|generate_http_table)\(/);
const code = source.slice(start, end);

const decode = (s) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
	.replace(/&#39;/g, "'").replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&');

function render(kind, topic, content, advanced) {
	let rows = '';
	const context = {
		$: (sel) => ({
			text() {}, show() {}, hide() {}, empty() {}, filterable() {},
			append: (value) => { if (sel === `#${kind}_table tbody`) rows += value; },
			prop: () => (sel === '#topics_show_advanced' ? advanced : true)
		}),
		document: { getElementById: () => ({ open: true }) },
		get: () => undefined, console, cfg: {}, isV2: false, http_count: 0, udp_count: 0,
		_lang_v1: new Proxy({}, { get: () => 'text' }),
		resp: {
			health_state: { stats: {} }, doNotForward: {},
			http: kind === 'http' ? { [topic]: content } : {}, udp: kind === 'udp' ? { [topic]: content } : {}
		}
	};
	vm.runInNewContext(`${code}\ngenerate_${kind}_table(resp);`, context);
	return rows;
}

// All start tags with their decoded attributes
function tags(html) {
	return [...html.matchAll(/<([a-z]+)((?:[^>"]|"[^"]*")*)>/gi)].map(([, name, rest]) => ({
		name: name.toLowerCase(),
		attr: Object.fromEntries([...rest.matchAll(/([a-z-]+)="([^"]*)"/gi)].map((a) => [a[1], decode(a[2])]))
	}));
}
const shape = (html) => tags(html).map((t) => t.name + ' ' + Object.keys(t.attr).join(' '));

const topic = `dev/<u title="x">'&amp;\\/a  b`;
const original = topic + '/original';
const message = `</td><u title='y'>21 "°C" & more</u>`;

for (const kind of ['http', 'udp']) {
	for (const advanced of [false, true]) {
		const name = `${kind}, details ${advanced ? 'on' : 'off'}`;
		const html = render(kind, topic, { originaltopic: original, message, timestamp: 1700000000 }, advanced);
		const plain = render(kind, 'home/temp', { originaltopic: 'home/temp', message: 21.5, timestamp: 1700000000 }, advanced);
		assert(plain.includes('home/temp') && plain.includes('21.5'), name + ': normal values are shown as before');
		assert.deepStrictEqual(shape(html), shape(plain), name + ': same elements as for normal values');
		const text = decode(html.replace(/<(?:[^>"]|"[^"]*")*>/g, ''));
		assert(text.includes(topic) && text.includes(message), name + ': topic and payload are shown unchanged');

		const all = tags(html);
		const button = all.find((t) => 'onclick' in t.attr).attr;
		let deleted;
		vm.runInNewContext(`(function () { ${button.onclick} }).call(element)`,
			{ element: { dataset: { topic: button['data-topic'] } }, deleteTopic: (t) => { deleted = t; } });
		assert.strictEqual(deleted, kind === 'http' ? original : topic, name + ': the button deletes this topic');
		assert(!button.onclick.includes('dev/'), name + ': the topic is not part of the script');

		const copy = all.find((t) => t.attr.class === 'datahidden').attr.value;
		assert.strictEqual(copy, kind === 'http' ? topic : 'MQTT:\\i' + topic.replace('\\', '\\\\') + '=\\i\\v', name + ': copied value');
		if (advanced) {
			const boxes = all.filter((t) => t.attr.type === 'checkbox').map((t) => t.attr.id);
			assert.deepStrictEqual(boxes, ['cache_disabled', 'reset_after_send', 'do_not_forward'].map((b) => `${kind}_${b}_${topic}`),
				name + ': check boxes keep the topic in their id');
		}
	}
}
console.log('mqtt_gateway_v1_escape: ok');
