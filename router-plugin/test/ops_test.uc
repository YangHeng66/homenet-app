'use strict';

let t = require('t');
let core = require('homectl.core');
let test = t.test, eq = t.eq, ok = t.ok;

test('backup_id_ok：只认插件自己起的名字，挡住路径穿越', () => {
	ok(core.backup_id_ok('backup-OpenWrt-20261121-0930.tar.gz'));
	ok(core.backup_id_ok('auto-before-restore-20261121-0930.tar.gz'));
	ok(!core.backup_id_ok('../etc/shadow'));
	ok(!core.backup_id_ok('a/b.tar.gz'));
	ok(!core.backup_id_ok('x.tar'));
	ok(!core.backup_id_ok(".tar.gz"));
});

test('backup_name：主机名里的怪字符换掉', () => {
	eq(core.backup_name('backup', 'My Router!', { year: 2026, mon: 11, mday: 1, hour: 9, min: 5 }), 'backup-My-Router--20261101-0905.tar.gz');
	ok(core.backup_id_ok(core.backup_name('auto', 'OpenWrt', { year: 2026, mon: 1, mday: 2, hour: 3, min: 4 })));
});

test('wd_step：拿到 IP 但网关连续 3 分钟 ping 不通才重置，两次重置至少隔 5 分钟', () => {
	let st = {};
	eq(core.wd_step(st, { up: true, ping: false, now: 1000 }), null);
	eq(core.wd_step(st, { up: true, ping: false, now: 1060 }), null);
	eq(core.wd_step(st, { up: true, ping: false, now: 1120 }), 'ping');
	eq(core.wd_step(st, { up: true, ping: false, now: 1180 }), null, '刚重置过');
	eq(core.wd_step(st, { up: true, ping: true, now: 1240 }), null);
	eq(st.fail, 0, 'ping 通了清零');
});

test('wd_step：一直拿不到 IP 超过 4 分钟重置', () => {
	let st = { last_reset: 0 };
	eq(core.wd_step(st, { up: false, now: 10000 }), null);
	eq(core.wd_step(st, { up: false, now: 10180 }), null);
	eq(core.wd_step(st, { up: false, now: 10240 }), 'noip');
	eq(core.wd_step(st, { up: true, ping: true, now: 10300 }), null);
	eq(st.down_since, null, '拿到 IP 后清掉');
});

test('wd_count：按天数重置次数', () => {
	let st = {};
	core.wd_count(st, '2026-11-20'); core.wd_count(st, '2026-11-20');
	eq(st.resets, { day: '2026-11-20', n: 2 });
	core.wd_count(st, '2026-11-21');
	eq(st.resets, { day: '2026-11-21', n: 1 });
	eq(core.wd_today(st, '2026-11-22'), 0);
});

test('parse_exit_ip：trace、JSON、纯文本都能取到 IP', () => {
	eq(core.parse_exit_ip('fl=1\nip=203.0.113.24\nloc=US\n'), '203.0.113.24');
	eq(core.parse_exit_ip('{"ip":"198.51.100.7","country":"JP"}'), '198.51.100.7');
	eq(core.parse_exit_ip('{"query":"2001:db8::1"}'), '2001:db8::1');
	eq(core.parse_exit_ip(' 203.0.113.9\n'), '203.0.113.9');
	eq(core.parse_exit_ip('<html>error</html>'), null);
});

test('alerts_eval：出口不对提醒，恢复再报', () => {
	let st = {}, th = { quota: 0, wan: 0 };
	eq(core.alerts_eval(st, { exit_ip: '203.0.113.24', exit_expect: '203.0.113.24' }, th), []);
	let a = core.alerts_eval(st, { exit_ip: '198.51.100.1', exit_expect: '203.0.113.24' }, th);
	eq([a[0].key, a[0].level], ['exit', 'bad']);
	eq(core.alerts_eval(st, { exit_ip: '198.51.100.1', exit_expect: '203.0.113.24' }, th), []);
	eq(core.alerts_eval(st, { exit_ip: null, exit_expect: '203.0.113.24' }, th), [], '没核对到保持原状态');
	a = core.alerts_eval(st, { exit_ip: '203.0.113.24', exit_expect: '203.0.113.24' }, th);
	eq([a[0].key, a[0].level], ['exit', 'ok']);
});

test('led_plan：关灯前记下原样，开灯按记录恢复', () => {
	let leds = { 'white:status': { trigger: 'default-on', brightness: 1 }, 'mt76-phy0': { trigger: 'phy0tpt', brightness: 0 } };
	eq(core.led_plan(false, leds, null), {
		save: leds,
		ops: [['white:status', 'none', 0], ['mt76-phy0', 'none', 0]],
	});
	eq(core.led_plan(true, { 'white:status': { trigger: 'none', brightness: 0 } }, leds).ops, [['white:status', 'default-on', 1]], '只恢复还存在的灯');
	eq(core.led_plan(true, leds, null).ops, [], '没有记录就不动');
});

test('parse_led_trigger：取方括号里的当前触发器', () => {
	eq(core.parse_led_trigger('none timer [default-on] netdev phy0tpt'), 'default-on');
	eq(core.parse_led_trigger('none timer'), 'none');
});

t.done('ops');
