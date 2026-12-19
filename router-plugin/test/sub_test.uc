'use strict';

let t = require('t');
let core = require('homectl.core');
let test = t.test, eq = t.eq, ok = t.ok;

test('sub_url_ok：只收 http / https，挡住引号、空格、反斜杠', () => {
	ok(core.sub_url_ok('https://sub.example.com/abc/clash.yaml?x=1&y=2'));
	ok(core.sub_url_ok('http://[fd00::1]:8080/a'));
	for (let u in ['ftp://a/b', 'file:///etc/shadow', "https://a/'b", 'https://a/b c', 'https://a/`id`', 'https://a/\\', 'https://a/b\nc', 'https://a', 1, null])
		ok(!core.sub_url_ok(u), sprintf('%J', u));
});

test('mask_url：不露路径里的 token 和账号', () => {
	eq(core.mask_url('https://sub.example.com/0123456789abcdef/clash.yaml'), 'https://sub.example.com/…yaml');
	eq(core.mask_url('https://u:p@sub.example.com/x'), 'https://sub.example.com/…');
	eq(core.mask_url(null), '…');
});

test('sub_id_ok', () => {
	ok(core.sub_id_ok('subscription') && core.sub_id_ok('hn_0a1b'));
	ok(!core.sub_id_ok('../x') && !core.sub_id_ok('a.b') && !core.sub_id_ok(''));
});

t.done('sub');
