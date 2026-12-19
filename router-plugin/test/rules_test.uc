'use strict';

let t = require('t');
let core = require('homectl.core');
let test = t.test, eq = t.eq, ok = t.ok;

test('norm_domain：网址、大写、端口、末尾点都规整成域名', () => {
	eq(core.norm_domain('https://WWW.Example.com:443/path?q=1'), 'www.example.com');
	eq(core.norm_domain('example.com.'), 'example.com');
	eq(core.norm_domain('localhost'), null, '要有点');
	eq(core.norm_domain('a b.com'), null);
	eq(core.norm_domain("x.com';reboot"), null);
});

test('target_ok：分组名允许中文和 emoji，挡住逗号和控制字符', () => {
	ok(core.target_ok('🤖 Claude'));
	ok(core.target_ok('DIRECT'));
	ok(!core.target_ok('a,b'));
	ok(!core.target_ok(''));
	ok(!core.target_ok('a\nb'));
});

test('provider_id：同一个目标分组总是同一个名字，只含安全字符', () => {
	let a = core.provider_id('🤖 Claude');
	eq(a, core.provider_id('🤖 Claude'));
	ok(a != core.provider_id('DIRECT'));
	ok(match(a, /^homectl_r_[0-9a-f]{8}$/) != null, a);
});

test('rules_plan：按目标分组分成规则集，顺序按第一次出现', () => {
	let p = core.rules_plan([
		{ domain: 'a.com', target: 'G1' }, { domain: 'b.com', target: 'DIRECT' }, { domain: 'c.com', target: 'G1' },
	], null, []);
	eq(map(p.sets, s => [s.target, s.lines]), [
		['G1', ['DOMAIN-SUFFIX,a.com', 'DOMAIN-SUFFIX,c.com']],
		['DIRECT', ['DOMAIN-SUFFIX,b.com']],
	]);
	eq(p.sets[0].name, core.provider_id('G1'));
});

test('rules_plan：“全部代理”的设备按 IP 进单独的规则集，排在最前面', () => {
	let p = core.rules_plan([{ domain: 'a.com', target: 'G1' }], 'Proxy', ['192.168.1.20', '192.168.1.21']);
	eq(p.sets[0], { name: 'homectl_src_proxy', target: 'Proxy', lines: ['SRC-IP-CIDR,192.168.1.20/32', 'SRC-IP-CIDR,192.168.1.21/32'] });
	eq(length(p.sets), 2);
	let q = core.rules_plan([], 'Proxy', []);
	eq(q.sets[0].lines, [], '没有设备时规则集为空，但段保留（以后加设备不用重启）');
});

test('nikki_sig：只看规则集名字和目标，内容变了不算（内容热加载）', () => {
	let a = core.rules_plan([{ domain: 'a.com', target: 'G1' }], null, []);
	let b = core.rules_plan([{ domain: 'z.com', target: 'G1' }], null, []);
	let c = core.rules_plan([{ domain: 'a.com', target: 'G2' }], null, []);
	eq(core.nikki_sig(a.sets), core.nikki_sig(b.sets));
	ok(core.nikki_sig(a.sets) != core.nikki_sig(c.sets));
});

test('cron_ok：五段，只允许数字、* / , -', () => {
	ok(core.cron_ok('0 1 * * *'));
	ok(core.cron_ok('*/30 * * * 1-5'));
	ok(core.cron_ok('0 3,20 * * *'));
	ok(!core.cron_ok('0 1 * *'));
	ok(!core.cron_ok('0 1 * * * reboot'));
	ok(!core.cron_ok('@daily'));
	ok(!core.cron_ok('0 1 * * *; reboot'));
});

test('task_action_ok：定时任务只能做白名单里的事', () => {
	ok(core.task_action_ok('reboot'));
	ok(core.task_action_ok('backup'));
	ok(core.task_action_ok('wifi:all:off'));
	ok(core.task_action_ok('wifi:5g:on'));
	ok(core.task_action_ok('scene:s_0123456789ab'));
	ok(core.task_action_ok('sub_update'));
	ok(!core.task_action_ok('wifi:6g:off'));
	ok(!core.task_action_ok('sh:reboot'));
	ok(!core.task_action_ok('scene:../x'));
});

test('scene_step_ok：场景步骤白名单', () => {
	ok(core.scene_step_ok('mode:rule'));
	ok(core.scene_step_ok('select:🎨Pixiv|♾️Auto Select'));
	ok(core.scene_step_ok('wifi:2g:off'));
	ok(core.scene_step_ok('block:AA:BB:CC:00:00:01:on'));
	ok(!core.scene_step_ok('mode:tun'));
	ok(!core.scene_step_ok('select:onlygroup'));
	ok(!core.scene_step_ok('block:zz:on'));
	ok(!core.scene_step_ok('exec:rm -rf /'));
});

test('parse_step：拆成结构', () => {
	eq(core.parse_step('select:G|N'), { kind: 'select', group: 'G', node: 'N' });
	eq(core.parse_step('block:AA:BB:CC:00:00:01:off'), { kind: 'block', mac: 'AA:BB:CC:00:00:01', on: false });
	eq(core.parse_step('wifi:all:on'), { kind: 'wifi', band: 'all', on: true });
	eq(core.parse_step('mode:global'), { kind: 'mode', mode: 'global' });
});

test('fnv32：已知值', () => {
	eq(core.fnv32(''), '811c9dc5');
	eq(core.fnv32('a'), 'e40c292c');
});

t.done('rules');
