'use strict';

let t = require('t');
let core = require('homectl.core');
let test = t.test, eq = t.eq, ok = t.ok, has = t.has;

test('norm_mac 统一成大写冒号格式', () => {
	eq(core.norm_mac('aa-bb-cc-dd-ee-0f'), 'AA:BB:CC:DD:EE:0F');
	eq(core.norm_mac(' 02:5a:11:3c:9e:12 '), '02:5A:11:3C:9E:12');
	eq(core.norm_mac('02:5a:11:3c:9e'), null);
	eq(core.norm_mac('02:5a:11:3c:9e:1g'), null);
	eq(core.norm_mac(12), null);
	eq(core.mac_section('02:5A:11:3C:9E:12'), 'c_025a113c9e12');
});

test('note_ok 允许中文，挡住控制字符、引号和超长', () => {
	ok(core.note_ok('客厅电视'));
	ok(core.note_ok('Pixel 9 · 我的'));
	ok(!core.note_ok(''));
	ok(!core.note_ok(' 前后空格 '));
	ok(!core.note_ok("a'b"));
	ok(!core.note_ok('a\nb'));
	ok(core.note_ok('一二三四五六七八九十一二三四五六七八九十一二三四'), '24 个汉字');
	ok(!core.note_ok('一二三四五六七八九十一二三四五六七八九十一二三四五'), '25 个汉字');
	ok(!core.note_ok('\xe4\xb8'), '截断的 UTF-8');
	eq(core.utf8_len('a中😀'), 3);
});

test('lan_net 兼容 CIDR 写法和 netmask 写法', () => {
	eq(core.lan_net('192.168.8.1/24'), { ip: '192.168.8.1', cidr: '192.168.8.0/24' });
	eq(core.lan_net('10.0.0.1', '255.255.0.0'), { ip: '10.0.0.1', cidr: '10.0.0.0/16' });
	eq(core.lan_net(['192.168.1.1/24']), { ip: '192.168.1.1', cidr: '192.168.1.0/24' });
	eq(core.lan_net('192.168.1.1'), { ip: '192.168.1.1', cidr: '192.168.1.0/24' }, '没写掩码按 /24');
	eq(core.lan_net('300.1.1.1/24'), null);
	eq(core.lan_net('192.168.1.1/4'), null);
});

test('parse_arp 只取指定网卡、跳过未解析的条目', () => {
	let text = 'IP address       HW type     Flags       HW address            Mask     Device\n' +
		'192.168.0.101    0x1         0x0         00:00:00:00:00:00     *        eth0\n' +
		'192.168.1.20     0x1         0x2         aa:c1:b3:8c:c1:36     *        br-lan\n' +
		'192.168.1.21     0x1         0x0         00:00:00:00:00:00     *        br-lan\n';
	eq(core.parse_arp(text, 'br-lan'), { '192.168.1.20': 'AA:C1:B3:8C:C1:36' });
});

test('kbps_ok：0 不限，64 起，整数', () => {
	ok(core.kbps_ok(0)); ok(core.kbps_ok(64)); ok(core.kbps_ok(1000000));
	ok(!core.kbps_ok(10)); ok(!core.kbps_ok(1.5)); ok(!core.kbps_ok('100')); ok(!core.kbps_ok(-1));
});

test('nft_table 用 LAN 网卡和网段生成，不写死地址', () => {
	let s = core.nft_table({ device: 'br-lan', ip: '192.168.1.1', cidr: '192.168.1.0/24' });
	has(s, 'table inet homectl {');
	has(s, 'iifname "br-lan" jump lan_in');
	has(s, 'ip saddr 192.168.1.0/24 update @up4 { ip saddr }');
	has(s, 'ip saddr 192.168.1.1 return');
	has(s, 'priority mangle - 20');
	has(s, 'ip daddr 192.168.1.1 return', '发给路由器自己的不计不拦');
});

test('nft_ctl：限速、暂停、直连各自落到对应的链和集合', () => {
	let s = core.nft_ctl([
		{ mac: 'AA:BB:CC:DD:EE:01', ip: '192.168.1.20', policy: 'rule', limit_down: 8000, limit_up: 0, blocked: false },
		{ mac: 'AA:BB:CC:DD:EE:02', ip: null, policy: 'direct', limit_down: 8000, limit_up: 2000, blocked: true },
	], 4);
	has(s, 'flush chain inet homectl ctl_up');
	has(s, 'add rule inet homectl ctl_down ip daddr 192.168.1.20 limit rate over 1000 kbytes/second burst 1000 kbytes drop');
	has(s, 'add rule inet homectl ctl_up ether saddr aa:bb:cc:dd:ee:02 limit rate over 250 kbytes/second');
	ok(index(s, 'ip daddr null') < 0, '没有 IP 的设备不生成下行限速');
	has(s, 'add element inet homectl blocked { aa:bb:cc:dd:ee:02 }');
	has(s, 'add element inet homectl direct { aa:bb:cc:dd:ee:02 }');
	has(s, 'ether saddr @direct ip dscp set 4');
});

test('nft_ctl：没有 nikki 的绕过 DSCP 时不生成直连规则', () => {
	let s = core.nft_ctl([{ mac: 'AA:BB:CC:DD:EE:02', policy: 'direct', limit_down: 0, limit_up: 0, blocked: false }], null);
	ok(index(s, 'dscp') < 0);
	ok(index(s, 'add element inet homectl direct') < 0);
});

test('pick_dscp 解析 nikki 的 bypass_dscp', () => {
	eq(core.pick_dscp('4'), 4);
	eq(core.pick_dscp(['x', '46']), 46);
	eq(core.pick_dscp('99 4'), 4);
	eq(core.pick_dscp(null), null);
});

test('parse_set_counters 读 nft -j 的集合计数', () => {
	let js = { nftables: [{ metainfo: {} }, { set: { name: 'up4', elem: [
		{ elem: { val: '192.168.1.20', counter: { packets: 6, bytes: 6168 }, expires: 80000 } },
		{ elem: { val: '192.168.1.21', counter: { packets: 0, bytes: 0 } } },
	] } }] };
	eq(core.parse_set_counters(js), { '192.168.1.20': 6168, '192.168.1.21': 0 });
	eq(core.parse_set_counters(null), {});
});

test('rates：两次采样相减；第一次为 0；计数变小时不出负数', () => {
	let a = { at: 1000, up: { '1.1.1.1': 1000 }, down: { '1.1.1.1': 5000 } };
	let b = { at: 3000, up: { '1.1.1.1': 3000, '1.1.1.2': 10 }, down: { '1.1.1.1': 4000 } };
	eq(core.rates(null, a), { '1.1.1.1': { up: 0, down: 0 } });
	eq(core.rates(a, b), { '1.1.1.1': { up: 1000, down: 2000 }, '1.1.1.2': { up: 0, down: 0 } });
});

test('accumulate：按 MAC 累加今日用量，跨天清零并交出昨天', () => {
	let st = {}, arp = { '1.1.1.1': 'AA:00:00:00:00:01' };
	eq(core.accumulate(st, { up: { '1.1.1.1': 100 }, down: { '1.1.1.1': 1000 } }, arp, '2026-11-21'), null);
	eq(st.today, {}, '第一次只记基线');
	core.accumulate(st, { up: { '1.1.1.1': 150 }, down: { '1.1.1.1': 3000 } }, arp, '2026-11-21');
	eq(st.today, { 'AA:00:00:00:00:01': { up: 50, down: 2000 } });
	core.accumulate(st, { up: { '1.1.1.1': 10 }, down: { '1.1.1.1': 3000 } }, arp, '2026-11-21');
	eq(st.today['AA:00:00:00:00:01'].up, 60, '计数被重置时当前值算增量');
	let r = core.accumulate(st, { up: { '1.1.1.1': 20 }, down: { '1.1.1.1': 3500 } }, arp, '2026-11-22');
	eq(r, { day: '2026-11-21', today: { 'AA:00:00:00:00:01': { up: 60, down: 2000 } } });
	eq(st.today, { 'AA:00:00:00:00:01': { up: 10, down: 500 } }, '新一天从跨天这一拍开始算');
});

test('accumulate：不认识 MAC 的地址不计', () => {
	let st = {};
	core.accumulate(st, { up: { '1.1.1.9': 100 } }, {}, 'd');
	core.accumulate(st, { up: { '1.1.1.9': 200 } }, {}, 'd');
	eq(st.today, {});
});

test('日志：校验和裁剪', () => {
	ok(core.log_entry_ok({ status: 'ok', action: '暂停 电视', detail: '' }));
	ok(!core.log_entry_ok({ status: 'bad', action: 'x' }));
	ok(!core.log_entry_ok({ status: 'ok', action: '' }));
	ok(!core.log_entry_ok({ status: 'ok', action: 'a\nb' }));
	let l = [];
	for (let i = 0; i < core.LOG_MAX + 5; i++) l = core.log_push(l, { n: i });
	eq(length(l), core.LOG_MAX);
	eq(l[0].n, core.LOG_MAX + 4, '新的在前');
});

test('txn_id_ok', () => {
	ok(core.txn_id_ok('0123456789ab'));
	ok(!core.txn_id_ok('0123456789AB'));
	ok(!core.txn_id_ok('../etc'));
});

t.done('core');
