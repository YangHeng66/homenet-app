// homectl 的“动作”层：调代理内核接口、写 nikki 的规则段、执行场景步骤和定时任务。
// rpcd 插件和 run-task 共用；会改代理配置、Wi-Fi 的操作都在这里，便于审查。
'use strict';

let fs = require('fs');
let core = require('homectl.core');
let sys = require('homectl.sys');

/* ---------- 代理内核（mihomo）控制接口 ---------- */

function urlenc(s) {
	let o = '';
	for (let i = 0; i < length(s); i++) {
		let c = ord(s, i);
		o += (c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 45 || c == 46 || c == 95 || c == 126)
			? chr(c) : sprintf('%%%02X', c);
	}
	return o;
}

// 控制接口地址和密钥：nikki 或 OpenClash 的 uci；都没有返回 null
function mh_conf() {
	let c = sys.cursor();
	let listen = c.get('nikki', 'mixin', 'api_listen');
	if (listen) return { port: match(listen, /:([0-9]+)$/)?.[1] ?? '9090', secret: c.get('nikki', 'mixin', 'api_secret') ?? '' };
	let p = c.get('openclash', 'config', 'cn_port');
	if (p) return { port: p, secret: c.get('openclash', 'config', 'dashboard_password') ?? '' };
	return null;
}

// 密钥放 0600 的头文件里，不出现在进程参数中
function mh(method, path, body) {
	let conf = mh_conf();
	if (!conf || !sys.has_cmd('curl')) return { code: 0, body: '', err: !conf ? '找不到代理内核的控制接口配置' : '需要 curl' };
	sys.ensure_dirs();
	let hf = sys.P.run + '/mh.h';
	let f = fs.open(hf, 'w', 0600);
	f.write('Authorization: Bearer ' + conf.secret + '\nContent-Type: application/json\n');
	f.close();
	let a = ['curl', '-s', '-g', '-m', '15', '-X', method, '-H', '@' + hf, '-w', '\n@@HTTP@@%{http_code}'];
	if (body != null) push(a, '--data-raw', sprintf('%J', body));
	push(a, 'http://127.0.0.1:' + conf.port + path);
	let r = sys.run(a), i = rindex(r.out, '\n@@HTTP@@');
	return i >= 0 ? { code: +substr(r.out, i + 9), body: substr(r.out, 0, i) } : { code: 0, body: r.out, err: '连不上代理内核' };
}

const mh_ok = r => r.code >= 200 && r.code < 300;

/* ---------- 我的规则 ---------- */

function rule_sec(domain) { return 'r_' + core.fnv32(domain); }

function rules_list() {
	let out = [];
	sys.cursor().foreach('homectl', 'rule', s => {
		let d = core.norm_domain(s.domain);
		if (d && core.target_ok(s.target)) push(out, { domain: d, target: s.target, added: +(s.added ?? 0) });
	});
	return sort(out, (a, b) => b.added - a.added);
}

function rules_save(domain, target) {
	let c = sys.cursor(), sec = rule_sec(domain);
	c.set('homectl', sec, 'rule');
	c.set('homectl', sec, 'domain', domain);
	c.set('homectl', sec, 'target', target);
	c.set('homectl', sec, 'added', '' + time());
	c.save('homectl');
	return c.commit('homectl');
}

function rules_remove(domain) {
	let c = sys.cursor(), sec = rule_sec(domain);
	if (c.get('homectl', sec) == null) return false;
	c.delete('homectl', sec);
	c.save('homectl');
	return c.commit('homectl');
}

function proxy_group() { return sys.cursor().get('homectl', 'rules', 'proxy_group') ?? null; }

function plan() {
	let l = sys.lan(), ips = l ? sys.ip_of(sys.arp(l.device)) : {};
	let pips = [];
	for (let c in sys.clients_cfg()) if (c.policy == 'proxy' && ips[c.mac]) push(pips, ips[c.mac]);
	let pg = proxy_group();
	// 规则按添加顺序进规则集：先加的在前
	return core.rules_plan(reverse(rules_list()), pg, sort(pips));
}

const NIKKI_RUN = '/etc/nikki/run';

// mihomo 只允许读它工作目录里的文件，规则集文件放在 nikki 的 run 目录下；/etc/homectl/rules 留一份
function write_sets(sets) {
	fs.mkdir(sys.P.etc + '/rules', 0700);
	fs.mkdir(NIKKI_RUN + '/homectl', 0755);
	for (let s in sets) {
		let text = length(s.lines) ? join('\n', s.lines) + '\n' : '';
		fs.writefile(sys.P.etc + '/rules/' + s.name + '.list', text);
		fs.writefile(NIKKI_RUN + '/homectl/' + s.name + '.list', text);
	}
}

function nikki_ok() { return fs.access('/etc/init.d/nikki') && sys.cursor().get('nikki', 'config') != null; }

function applied_sig() { return sys.cursor().get('homectl', 'rules', 'applied_sig') ?? ''; }

function rules_status() {
	let p = plan();
	return { backend: nikki_ok() ? 'nikki' : null, pending: core.nikki_sig(p.sets) != applied_sig(), sets: length(p.sets) };
}

// 内容变了：重写文件、让 mihomo 重读对应的规则集（不用重启）。规则集还没进 nikki 配置时返回 pending
function rules_refresh() {
	let p = plan();
	write_sets(p.sets);
	if (core.nikki_sig(p.sets) != applied_sig()) return { pending: true };
	let errs = [];
	for (let s in p.sets) {
		let r = mh('PUT', '/providers/rules/' + urlenc(s.name));
		if (!mh_ok(r)) push(errs, s.name + '：' + (r.err ?? 'HTTP ' + r.code));
	}
	return { pending: false, errors: errs };
}

/*
 * 写 nikki 的 rule_provider / rule 段（名字都以 homectl_ 开头，排在用户自己的规则前面），打开 mixin 的两个开关。
 * 调用方负责之后重启 nikki——这一步会断开所有经代理的连接。
 */
function rules_apply_nikki() {
	if (!nikki_ok()) return 'nikki 没装或没有配置';
	let p = plan();
	write_sets(p.sets);
	let c = sys.cursor();
	let old = [];
	for (let t in ['rule_provider', 'rule']) c.foreach('nikki', t, s => { if (substr(s['.name'], 0, 8) == 'homectl_') push(old, s['.name']); });
	for (let n in old) c.delete('nikki', n);
	let i = 0;
	for (let s in p.sets) {
		let pn = 'homectl_p_' + substr(s.name, 8), rn = 'homectl_q_' + substr(s.name, 8);
		c.set('nikki', pn, 'rule_provider');
		for (let k, v in { enabled: '1', name: s.name, type: 'file', file_path: NIKKI_RUN + '/homectl/' + s.name + '.list', file_format: 'text', behavior: 'classical' })
			c.set('nikki', pn, k, v);
		c.set('nikki', rn, 'rule');
		for (let k, v in { enabled: '1', type: 'RULE-SET', matcher: s.name, node: s.target }) c.set('nikki', rn, k, v);
		c.reorder('nikki', rn, i++);
	}
	c.set('nikki', 'mixin', 'rule_provider', '1');
	c.set('nikki', 'mixin', 'rule', '1');
	c.save('nikki');
	if (!c.commit('nikki')) return '写 nikki 配置失败';
	sys.set_opts('rules', 'rules', { applied_sig: core.nikki_sig(p.sets) });
	return null;
}

/* ---------- 场景步骤、定时任务 ---------- */

function radios(band) {
	let out = [];
	sys.cursor().foreach('wireless', 'wifi-device', s => { if (band == 'all' || s.band == band) push(out, s['.name']); });
	return out;
}

function wifi_set(band, on) {
	let c = sys.cursor(), rs = radios(band);
	if (!length(rs)) return '没有 ' + band + ' 射频';
	for (let r in rs) c.set('wireless', r, 'disabled', on ? '0' : '1');
	c.save('wireless');
	if (!c.commit('wireless')) return '写 wireless 配置失败';
	sys.spawn('sleep 1; wifi reload');
	return null;
}

// 执行一个场景步骤，返回错误文本或 null
function run_step(step) {
	let s = core.parse_step(step);
	if (!s) return '步骤不认识：' + step;
	if (s.kind == 'mode') { let r = mh('PATCH', '/configs', { mode: s.mode }); return mh_ok(r) ? null : '切模式失败（' + (r.err ?? 'HTTP ' + r.code) + '）'; }
	if (s.kind == 'select') { let r = mh('PUT', '/proxies/' + urlenc(s.group), { name: s.node }); return mh_ok(r) ? null : '切 ' + s.group + ' 失败（' + (r.err ?? 'HTTP ' + r.code) + '）'; }
	if (s.kind == 'wifi') return wifi_set(s.band, s.on);
	if (s.kind == 'block') { if (!sys.client_save(s.mac, { blocked: s.on })) return '写 uci 失败'; return sys.apply_ctl(); }
	return '步骤不认识：' + step;
}

function scenes_list() {
	let out = [];
	sys.cursor().foreach('homectl', 'scene', s => {
		push(out, {
			id: s['.name'], name: s.name ?? '', desc: s.desc ?? '', icon: s.icon ?? 'spark', hazard: s.hazard == '1',
			steps: filter(type(s.step) == 'array' ? s.step : s.step ? [s.step] : [], core.scene_step_ok),
		});
	});
	return out;
}

function scene_run(id) {
	let sc = filter(scenes_list(), x => x.id == id)[0];
	if (!sc) return { err: '没有这个场景' };
	let errs = [];
	for (let st in sc.steps) { let e = run_step(st); if (e) push(errs, e); }
	sys.set_opts('main', 'homectl', { active_scene: id });
	sys.log_add({ status: length(errs) ? 'err' : 'ok', action: '切换场景「' + sc.name + '」', detail: length(errs) ? join('；', errs) : length(sc.steps) + ' 步' });
	return { errors: errs };
}

function tasks_list() {
	let out = [];
	sys.cursor().foreach('homectl', 'task', s => {
		if (!core.cron_ok(s.cron) || !core.task_action_ok(s.action)) return;
		push(out, { id: s['.name'], name: s.name ?? '', schedule: s.schedule ?? '', cron: s.cron, icon: s.icon ?? 'sync', action: s.action, enabled: s.enabled != '0' });
	});
	return out;
}

// crontab：每分钟的 tick + 启用的定时任务，都带 #homectl 标记
function cron_sync() {
	let lines = ['* * * * * ' + sys.P.libexec + '/tick'];
	for (let t in tasks_list()) if (t.enabled) push(lines, t.cron + ' ' + sys.P.libexec + '/run-task ' + t.id);
	return sys.cron_set(lines);
}

function sub_update() {
	// nikki 用的是整份订阅：没有 provider 可刷新，走下载、校验、变了才重启那一套。sub 依赖本模块，只能在这里再加载
	let sub = require('homectl.sub');
	if (nikki_ok() && sub.active_id(sys.cursor())) return sub.job(null);
	let r = mh('GET', '/providers/proxies');
	if (!mh_ok(r)) return '读订阅列表失败（' + (r.err ?? 'HTTP ' + r.code) + '）';
	let j = null;
	try { j = json(r.body); } catch (e) { }
	let errs = [];
	for (let n, p in j?.providers ?? {}) {
		if (p.vehicleType != 'HTTP') continue;
		let u = mh('PUT', '/providers/proxies/' + urlenc(n));
		if (!mh_ok(u)) push(errs, n);
	}
	return length(errs) ? '这些订阅更新失败：' + join('、', errs) : null;
}

function task_run(id) {
	let t = filter(tasks_list(), x => x.id == id)[0];
	if (!t) return '没有这个任务';
	let a = t.action, err = null, m;
	if (a == 'reboot') { sys.log_add({ status: 'ok', action: '定时任务「' + t.name + '」：重启路由器', detail: 'cron' }); sys.spawn('sleep 3; reboot'); return null; }
	if (a == 'backup') err = sys.backup_create('auto').err;
	else if (a == 'sub_update') err = sub_update();
	else if ((m = match(a, /^wifi:(2g|5g|all):(on|off)$/))) err = wifi_set(m[1], m[2] == 'on');
	else if ((m = match(a, /^scene:(.+)$/))) { let r = scene_run(m[1]); err = r.err ?? (length(r.errors ?? []) ? join('；', r.errors) : null); }
	sys.log_add({ status: err ? 'err' : 'ok', action: '定时任务「' + t.name + '」', detail: err ?? '完成' });
	return err;
}

return {
	urlenc, mh_conf, mh, mh_ok, rules_list, rules_save, rules_remove, proxy_group, plan, rules_status, rules_refresh, rules_apply_nikki, nikki_ok,
	radios, wifi_set, run_step, scenes_list, scene_run, tasks_list, cron_sync, task_run, sub_update,
};
