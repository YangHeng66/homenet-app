'use strict';

let t = require('t');
let core = require('homectl.core');
let test = t.test, eq = t.eq, ok = t.ok;

test('usage_add：WAN 计数增量累加到当天，跨天交出昨天', () => {
	let st = {};
	eq(core.usage_add(st, 1000, 100, '2026-11-20'), null);
	eq(st.today, 0, '第一次只记基线');
	core.usage_add(st, 3000, 600, '2026-11-20');
	eq(st.today, 2500);
	let r = core.usage_add(st, 4000, 700, '2026-11-21');
	eq(r, { day: '2026-11-20', bytes: 2500 });
	eq(st.today, 1100, '跨天这一拍算进新的一天');
	core.usage_add(st, 50, 10, '2026-11-21');
	eq(st.today, 1160, '网卡计数被重置（重启、重拨）时当前值算增量');
});

test('month_daily：本月每天的用量，下标 0 是 1 号，今天用实时值', () => {
	let days = { '2026-10-31': 9, '2026-11-01': 5, '2026-11-03': 7 };
	eq(core.month_daily(days, { year: 2026, mon: 11, mday: 4 }, 2), [5, 0, 7, 2]);
});

test('cycle_start：按每月重置日算本期开始日', () => {
	eq(core.cycle_start({ year: 2026, mon: 11, mday: 21 }, 1), '2026-11-01');
	eq(core.cycle_start({ year: 2026, mon: 11, mday: 21 }, 25), '2026-10-25');
	eq(core.cycle_start({ year: 2026, mon: 1, mday: 3 }, 15), '2025-12-15', '跨年');
	eq(core.cycle_start({ year: 2026, mon: 3, mday: 1 }, 31), '2026-02-28', '上个月没有 31 号时取月底');
	eq(core.cycle_start({ year: 2026, mon: 2, mday: 28 }, 31), '2026-02-28', '本月也没有 31 号时月底当天就是重置日');
});

test('cycle_used：本期已用 = 本期开始日起的历史 + 今天', () => {
	let days = { '2026-10-24': 100, '2026-10-25': 1, '2026-11-20': 2 };
	eq(core.cycle_used(days, { year: 2026, mon: 11, mday: 21 }, 25, 4), 7);
});

test('hist_push 定长；hist_view 按范围取并压缩点数', () => {
	let h = [];
	for (let i = 0; i < 1500; i++) h = core.hist_push(h, 1000 + i * 60, i, i * 2);
	eq(length(h), core.HIST_MAX);
	eq(h[0][0], 1000 + (1500 - core.HIST_MAX) * 60, '丢掉最旧的');
	let now = 1000 + 1499 * 60;
	let v = core.hist_view(h, now - 3600, now, 60);
	eq(v.step, 60);
	eq(length(v.down), 60);
	eq(v.down[59], 1499);
	let d = core.hist_view(h, now - 86400, now, 48);
	eq(length(d.down), 48);
	eq(d.step, 1800);
	ok(d.down[47] > 1400 && d.up[47] > 2800, '每段取平均');
});

test('hist_view：中间没有采样的时段补 0', () => {
	let h = [[0, 10, 1], [600, 30, 3]];
	let v = core.hist_view(h, -60, 600, 11);
	eq(v.down, [10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 30]);
});

test('events_prune 只留 24 小时内', () => {
	eq(core.events_prune([1, 100, 90000, 90001], 90100, 86400), [90000, 90001]);
});

test('alerts_eval：月流量到门限提醒一次，下一期再提醒', () => {
	let st = {}, th = { quota: 80, wan: 10 };
	let a = core.alerts_eval(st, { quota_pct: 79, wan_hour: 0, cycle: '2026-11-01' }, th);
	eq(a, []);
	a = core.alerts_eval(st, { quota_pct: 81, wan_hour: 0, cycle: '2026-11-01' }, th);
	eq(length(a), 1);
	eq(a[0].level, 'warn');
	eq(a[0].key, 'quota');
	eq(core.alerts_eval(st, { quota_pct: 95, wan_hour: 0, cycle: '2026-11-01' }, th), [], '同一期不重复');
	eq(length(core.alerts_eval(st, { quota_pct: 85, wan_hour: 0, cycle: '2026-12-01' }, th)), 1, '新一期重新算');
});

test('alerts_eval：每日限额到提醒门限提醒一次、用满再提醒一次，第二天重新算', () => {
	let st = {}, th = { quota: 80, wan: 0 };
	eq(core.alerts_eval(st, { day_pct: 70, day: '2026-11-21' }, th), []);
	let a = core.alerts_eval(st, { day_pct: 82, day: '2026-11-21' }, th);
	eq([a[0].key, a[0].level], ['day', 'warn']);
	eq(core.alerts_eval(st, { day_pct: 90, day: '2026-11-21' }, th), [], '同一天不重复');
	a = core.alerts_eval(st, { day_pct: 100, day: '2026-11-21' }, th);
	eq([a[0].key, a[0].level], ['day-full', 'bad']);
	eq(core.alerts_eval(st, { day_pct: 120, day: '2026-11-21' }, th), []);
	a = core.alerts_eval(st, { day_pct: 105, day: '2026-11-22' }, th);
	eq(map(a, x => x.key), ['day', 'day-full'], '新的一天一下子超了，两条都出');
});

test('alerts_eval：提醒门限设成 0 时只在用满时提醒', () => {
	let st = {};
	eq(core.alerts_eval(st, { day_pct: 90, day: 'd' }, { quota: 0, wan: 0 }), []);
	eq(map(core.alerts_eval(st, { day_pct: 100, day: 'd' }, { quota: 0, wan: 0 }), x => x.key), ['day-full']);
});

test('alerts_eval：没设套餐（quota_pct 为 null）不判断流量', () => {
	eq(core.alerts_eval({}, { quota_pct: null, wan_hour: 0, cycle: 'x' }, { quota: 80, wan: 10 }), []);
});

test('alerts_eval：WAN 断线到门限提醒，一小时没断再报恢复', () => {
	let st = {}, th = { quota: 80, wan: 3 };
	eq(core.alerts_eval(st, { wan_hour: 2 }, th), []);
	let a = core.alerts_eval(st, { wan_hour: 3 }, th);
	eq([a[0].key, a[0].level], ['wan', 'bad']);
	eq(core.alerts_eval(st, { wan_hour: 5 }, th), [], '还在断不重复报');
	eq(core.alerts_eval(st, { wan_hour: 1 }, th), [], '还没完全稳定');
	a = core.alerts_eval(st, { wan_hour: 0 }, th);
	eq([a[0].key, a[0].level], ['wan', 'ok']);
});

test('thresholds 校验和 webhook 地址', () => {
	ok(core.webhook_ok('https://ntfy.sh/my-topic'));
	ok(core.webhook_ok('http://192.168.1.5:8080/hook?a=1'));
	ok(!core.webhook_ok('ftp://x'));
	ok(!core.webhook_ok("https://x/'$(reboot)'"));
	ok(!core.webhook_ok('https://x/a b'));
});

test('alert_push：新的在前，最多 50 条', () => {
	let l = [];
	for (let i = 0; i < 55; i++) l = core.alert_push(l, { id: '' + i });
	eq(length(l), 50);
	eq(l[0].id, '54');
});

t.done('usage');
