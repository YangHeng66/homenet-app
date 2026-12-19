// homectl 的 I/O 层：文件、uci、nft、进程。rpcd 插件、apply、tick 共用。
// rpcd 是单线程的，插件里调用的外部命令都必须很快返回；慢的事交给 tick 或后台进程。
'use strict';

let fs = require('fs');
let uci = require('uci');
let core = require('homectl.core');

const P = {
	run: '/tmp/homectl',      // 运行时：计数基线、速率缓存、进行中的事务
	etc: '/etc/homectl',      // 持久：操作日志、流量日历（写得少，每小时最多一次）
	libexec: '/usr/libexec/homectl',
	// 集成测试的容器里没法加静态邻居，用环境变量换成假的 arp 表
	arp: getenv('HOMECTL_ARP') ?? '/proc/net/arp',
};

function ensure_dirs() {
	fs.mkdir(P.run, 0700);
	fs.mkdir(P.etc, 0700);
}

function read_json(path) {
	let s = fs.readfile(path);
	if (s == null) return null;
	try { return json(s); } catch (e) { return null; }
}

// 先写临时文件再 rename：掉电时要么是旧文件要么是新文件
function write_json(path, data) {
	let tmp = path + '.tmp', f = fs.open(tmp, 'w', 0600);
	if (!f) return false;
	f.write(sprintf('%J', data));
	f.close();
	return fs.rename(tmp, path);
}

/* ---------- 进程 ---------- */

function run_raw(cmd) {
	let h = fs.popen(cmd + '; echo "@@RC@@$?"', 'r');
	if (!h) return { code: -1, out: '' };
	let raw = h.read('all') ?? '';
	h.close();
	let i = rindex(raw, '@@RC@@');
	return i >= 0 ? { code: +trim(substr(raw, i + 6)), out: substr(raw, 0, i) } : { code: -1, out: raw };
}

// 返回 { code, out }；参数逐个加引号，不经过用户输入拼接
function run(argv, stdin) {
	let cmd = join(' ', map(argv, core.q)) + ' 2>&1';
	if (stdin != null) {
		let tmp = P.run + '/stdin.' + time();
		ensure_dirs();
		fs.writefile(tmp, stdin);
		cmd += ' <' + core.q(tmp);
		let r = run_raw(cmd);
		fs.unlink(tmp);
		return r;
	}
	return run_raw(cmd);
}

// 后台执行、立即返回
function spawn(cmd) { return system('( ' + cmd + ' ) </dev/null >/dev/null 2>&1 &') == 0; }

function logger(msg) { run(['logger', '-t', 'homectl', '--', substr(msg, 0, 400)]); }

function rand_id() { return hexenc(fs.readfile('/dev/urandom', 6)); }

function has_cmd(name) { return run_raw('command -v ' + core.q(name) + ' >/dev/null').code == 0; }

/* ---------- uci ---------- */

function cursor() { return uci.cursor(); }

function main_opt(name, dflt) { return cursor().get('homectl', 'main', name) ?? dflt; }

// LAN 网卡和网段：homectl.main.lan_device 可以覆盖，默认取 network.lan
function lan() {
	let c = cursor();
	let dev = c.get('homectl', 'main', 'lan_device') || c.get('network', 'lan', 'device') || 'br-lan';
	let net = core.lan_net(c.get('network', 'lan', 'ipaddr'), c.get('network', 'lan', 'netmask'));
	if (!net || !core.ifname_ok(dev)) return null;
	return { device: dev, ip: net.ip, cidr: net.cidr };
}

// nikki 认的“绕过 DSCP”。没装 nikki、没开代理、没设 bypass_dscp 都返回 null
function nikki_dscp() {
	let c = cursor();
	if (!fs.access('/etc/init.d/nikki') || c.get('nikki', 'proxy', 'enabled') == '0') return null;
	return core.pick_dscp(c.get('nikki', 'proxy', 'bypass_dscp'));
}

function flow_offload() {
	let on = false;
	cursor().foreach('firewall', 'defaults', s => { if (s.flow_offloading == '1') on = true; });
	return on;
}

function int_opt(v, dflt) { return v != null && match(v, /^[0-9]+$/) ? +v : dflt; }

function clients_cfg() {
	let out = [];
	cursor().foreach('homectl', 'client', s => {
		let mac = core.norm_mac(s.mac);
		if (!mac) return;
		push(out, {
			mac, note: s.note || null,
			policy: core.one_of(s.policy, core.POLICIES) ? s.policy : 'rule',
			limit_down: int_opt(s.limit_down, 0), limit_up: int_opt(s.limit_up, 0),
			blocked: s.blocked == '1',
		});
	});
	return out;
}

// patch 的值已校验过；全是默认值时删掉整段，配置文件里只留有设置的设备
function client_save(mac, patch) {
	let c = cursor(), sec = core.mac_section(mac);
	let cur = filter(clients_cfg(), x => x.mac == mac)[0] ??
		{ mac, note: null, policy: 'rule', limit_down: 0, limit_up: 0, blocked: false };
	for (let k, v in patch) cur[k] = v;
	c.delete('homectl', sec);
	if (cur.note || cur.policy != 'rule' || cur.limit_down || cur.limit_up || cur.blocked) {
		c.set('homectl', sec, 'client');
		c.set('homectl', sec, 'mac', mac);
		if (cur.note) c.set('homectl', sec, 'note', cur.note);
		if (cur.policy != 'rule') c.set('homectl', sec, 'policy', cur.policy);
		if (cur.limit_down) c.set('homectl', sec, 'limit_down', '' + cur.limit_down);
		if (cur.limit_up) c.set('homectl', sec, 'limit_up', '' + cur.limit_up);
		if (cur.blocked) c.set('homectl', sec, 'blocked', '1');
	}
	c.save('homectl');
	return c.commit('homectl') ? cur : null;
}

/* ---------- 地址 ---------- */

function arp(dev) { return core.parse_arp(fs.readfile(P.arp), dev); }

function ip_of(arp_map) {
	let m = {};
	for (let ip, mac in arp_map) m[mac] = ip;
	return m;
}

/* ---------- nft ---------- */

function nft(text) {
	let r = run(['nft', '-f', '-'], text);
	return r.code == 0 ? null : trim(r.out);
}

function table_ok() { return run(['nft', 'list', 'table', 'inet', 'homectl']).code == 0; }

function apply_ctl(l) {
	l ??= lan();
	if (!l) return '读不到 LAN 的网卡或地址（network.lan）';
	if (!table_ok()) {
		let err = nft(core.nft_table(l));
		if (err) return err;
	}
	let ips = ip_of(arp(l.device));
	let list = map(clients_cfg(), c => ({ ...c, ip: ips[c.mac] }));
	return nft(core.nft_ctl(list, nikki_dscp()));
}

// 建表（已存在就重建）并写入当前设置；返回错误文本或 null
function apply_all() {
	let l = lan();
	if (!l) return '读不到 LAN 的网卡或地址（network.lan）';
	if (table_ok()) {
		let err = nft('delete table inet homectl
');
		if (err) return err;
	}
	return apply_ctl(l);
}

function remove_table() { return table_ok() ? nft('delete table inet homectl\n') : null; }

function counters() {
	let out = { at: int(clock(true)[0] * 1000 + clock(true)[1] / 1000000), up: {}, down: {} };
	for (let dir in ['up', 'down']) {
		let r = run(['nft', '-j', 'list', 'set', 'inet', 'homectl', dir + '4']);
		if (r.code != 0) continue;
		try { out[dir] = core.parse_set_counters(json(r.out)); } catch (e) { }
	}
	return out;
}

/* ---------- cron ---------- */

const CRON_TAG = '#homectl';

// 只增删带 #homectl 标记的行，用户自己的定时任务原样保留
function cron_set(lines) {
	let cur = run(['crontab', '-l']);
	let keep = filter(split(cur.code == 0 ? cur.out : '', '\n'), l => length(l) && index(l, CRON_TAG) < 0);
	let all = [...keep, ...map(lines, l => l + ' ' + CRON_TAG)];
	return run(['crontab', '-'], join('\n', all) + '\n').code == 0;
}

/* ---------- 日志 ---------- */

function log_file() { return P.etc + '/log.json'; }

function log_list() { return read_json(log_file()) ?? []; }

function log_add(e) {
	ensure_dirs();
	return write_json(log_file(), core.log_push(log_list(), { time: time(), status: e.status, action: e.action, detail: e.detail ?? '' }));
}

/* ---------- 事务：到点自动恢复的改动（目前只有“暂停本机上网”） ---------- */

function txn_file() { return P.run + '/txn.json'; }

function txn_load() { return read_json(txn_file()); }

function txn_save(rec) { ensure_dirs(); return write_json(txn_file(), rec); }

function txn_clear() { fs.unlink(txn_file()); }

/* ---------- WAN ---------- */

function wan_iface() { return main_opt('wan_iface', 'wan'); }

// WAN 的三层网卡（PPPoE 时是 pppoe-wan）：先问 netifd，问不到用 uci 里的 device
function wan_dev() {
	let r = run(['ifstatus', wan_iface()]);
	if (r.code == 0) {
		try {
			let d = json(r.out)?.l3_device;
			if (core.ifname_ok(d)) return d;
		} catch (e) { }
	}
	let d = cursor().get('network', wan_iface(), 'device');
	return core.ifname_ok(d) ? d : null;
}

function net_bytes(dev) {
	let rx = fs.readfile('/sys/class/net/' + dev + '/statistics/rx_bytes');
	let tx = fs.readfile('/sys/class/net/' + dev + '/statistics/tx_bytes');
	return rx == null || tx == null ? null : { rx: +trim(rx), tx: +trim(tx) };
}

// hotplug 每次 WAN 断开追加一行时间戳
function wan_events_file() { return P.run + '/wan-events'; }

function wan_events() {
	let out = [];
	for (let l in split(fs.readfile(wan_events_file()) ?? '', '\n'))
		if (match(l, /^[0-9]+$/)) push(out, +l);
	return out;
}

function wan_events_save(list) {
	ensure_dirs();
	fs.writefile(wan_events_file(), length(list) ? join('\n', list) + '\n' : '');
}

/* ---------- 流量日历、套餐 ---------- */

function usage_file() { return P.etc + '/usage.json'; }

function usage_days() { return read_json(usage_file())?.days ?? {}; }

// 只留 400 天
function usage_save_day(day, bytes) {
	ensure_dirs();
	let days = usage_days();
	days[day] = bytes;
	let ks = sort(keys(days));
	for (let i = 0; i < length(ks) - 400; i++) delete days[ks[i]];
	return write_json(usage_file(), { days });
}

function usage_cfg() {
	let c = cursor();
	return {
		quota_mb: int_opt(c.get('homectl', 'usage', 'quota_mb'), 0),
		// 每日限额（MB），0 = 没有
		day_mb: int_opt(c.get('homectl', 'usage', 'day_mb'), 0),
		reset_day: core.clamp_int(int_opt(c.get('homectl', 'usage', 'reset_day'), 1), 1, 31, 1),
	};
}

function ensure_section(name, kind) {
	let c = cursor();
	if (c.get('homectl', name) == null) { c.set('homectl', name, kind); c.save('homectl'); c.commit('homectl'); }
}

function set_opts(sec, kind, vals) {
	ensure_section(sec, kind);
	let c = cursor();
	for (let k, v in vals) {
		if (v == null || v === '') c.delete('homectl', sec, k);
		else c.set('homectl', sec, k, '' + v);
	}
	c.save('homectl');
	return c.commit('homectl');
}

// 今天到现在的 WAN 用量（tick 写的运行状态）
function wan_state() { return read_json(P.run + '/wan.json') ?? read_json(P.etc + '/wan.json') ?? {}; }

/* ---------- 告警 ---------- */

function thresholds() {
	let c = cursor();
	return {
		temp: int_opt(c.get('homectl', 'alerts', 'temp'), 60),
		quota: int_opt(c.get('homectl', 'alerts', 'quota'), 80),
		wan: int_opt(c.get('homectl', 'alerts', 'wan'), 10),
		key_exit: c.get('homectl', 'alerts', 'key_exit') != '0',
		webhook: c.get('homectl', 'alerts', 'webhook') ?? '',
	};
}

function alerts_file() { return P.etc + '/alerts.json'; }

function alerts_list() { return read_json(alerts_file()) ?? []; }

function alerts_save(list) { ensure_dirs(); return write_json(alerts_file(), list); }

// 新告警：记下来，同时写操作记录；填了推送地址就在后台 POST 一份 JSON
function alert_raise(a) {
	let item = { id: rand_id(), time: time(), level: a.level, title: a.title, detail: a.detail ?? '', unread: true };
	alerts_save(core.alert_push(alerts_list(), item));
	log_add({ status: a.level == 'ok' ? 'ok' : 'err', action: '告警：' + a.title, detail: a.detail ?? '' });
	let hook = thresholds().webhook;
	if (core.webhook_ok(hook)) {
		let body = sprintf('%J', { title: a.title, message: a.detail ?? '', level: a.level, source: 'homectl' });
		let cmd = has_cmd('curl')
			? join(' ', map(['curl', '-s', '-m', '10', '-H', 'Content-Type: application/json', '-d', body, hook], core.q))
			: join(' ', map(['uclient-fetch', '-q', '-T', '10', '-O', '/dev/null', '--post-data=' + body, hook], core.q));
		spawn(cmd);
	}
	return item;
}

/* ---------- 配置备份（sysupgrade -b，存在 /etc/homectl/backups） ---------- */

function backup_dir() { return P.etc + '/backups'; }

function hostname() {
	let h = null;
	cursor().foreach('system', 'system', s => { h ??= s.hostname; });
	return h ?? trim(fs.readfile('/proc/sys/kernel/hostname') ?? 'OpenWrt');
}

function backups_list() {
	let out = [];
	for (let f in fs.lsdir(backup_dir()) ?? []) {
		if (!core.backup_id_ok(f)) continue;
		let st = fs.stat(backup_dir() + '/' + f);
		if (st) push(out, { id: f, time: st.mtime, size: st.size, auto: substr(f, 0, 5) == 'auto-' });
	}
	return sort(out, (a, b) => b.time - a.time);
}

// 留最近 keep_backups（默认 8）份
function backup_create(prefix) {
	ensure_dirs();
	fs.mkdir(backup_dir(), 0700);
	let name = core.backup_name(prefix, hostname(), localtime());
	let r = run(['sysupgrade', '-b', backup_dir() + '/' + name]);
	if (r.code != 0) return { err: trim(r.out) || 'sysupgrade -b 失败' };
	let keep = core.clamp_int(int_opt(main_opt('keep_backups'), 8), 2, 50, 8);
	let all = backups_list();
	for (let i = keep; i < length(all); i++) fs.unlink(backup_dir() + '/' + all[i].id);
	return { id: name };
}

const CHUNK = 49152;

function backup_read(id, offset) {
	let path = backup_dir() + '/' + id, st = fs.stat(path);
	if (!st) return null;
	let f = fs.open(path, 'r');
	if (!f) return null;
	f.seek(offset);
	let d = f.read(CHUNK) ?? '';
	f.close();
	return { size: st.size, offset, data: b64enc(d), eof: offset + length(d) >= st.size };
}

/* ---------- 网口和系统开关 ---------- */

// 用户自己已经有 WAN 看门狗（crontab 里别的 watchdog 行）时不再开第二个，免得两个一起重置
function watchdog_conflict() {
	let r = run(['crontab', '-l']);
	for (let l in split(r.code == 0 ? r.out : '', '\n'))
		if (index(l, CRON_TAG) < 0 && match(lc(l), /watchdog/) && !match(l, /^\s*#/)) return trim(l);
	return null;
}

function wan_status() {
	let r = run(['ifstatus', wan_iface()]);
	if (r.code != 0) return null;
	try { return json(r.out); } catch (e) { return null; }
}

function wan_phys() {
	let d = cursor().get('network', wan_iface(), 'device');
	return core.ifname_ok(d) ? d : wan_dev();
}

function leds() {
	let out = {};
	for (let n in fs.lsdir('/sys/class/leds') ?? []) {
		let b = fs.readfile('/sys/class/leds/' + n + '/brightness');
		if (b == null) continue;
		out[n] = { trigger: core.parse_led_trigger(fs.readfile('/sys/class/leds/' + n + '/trigger')), brightness: +trim(b) };
	}
	return out;
}

function led_apply(on) {
	let plan = core.led_plan(on, leds(), read_json(P.etc + '/leds.json'));
	if (plan.save && length(plan.save)) write_json(P.etc + '/leds.json', plan.save);
	for (let op in plan.ops) {
		fs.writefile('/sys/class/leds/' + op[0] + '/trigger', op[1]);
		if (op[1] == 'none') fs.writefile('/sys/class/leds/' + op[0] + '/brightness', '' + op[2]);
	}
	return true;
}

function eee_apply(off) {
	let dev = wan_phys();
	if (!dev) return 'WAN 网卡找不到';
	let r = run(['ethtool', '--set-eee', dev, 'eee', off ? 'off' : 'on']);
	return r.code == 0 ? null : trim(r.out) || 'ethtool 失败';
}

function dropbear_sections() {
	let out = [];
	cursor().foreach('dropbear', 'dropbear', s => push(out, s['.name']));
	return out;
}

function ssh_lan_only() {
	let secs = dropbear_sections();
	return length(secs) > 0 && cursor().get('dropbear', secs[0], 'Interface') == 'lan';
}

function ssh_set_lan_only(on) {
	let c = cursor();
	for (let s in dropbear_sections()) {
		if (on) c.set('dropbear', s, 'Interface', 'lan');
		else c.delete('dropbear', s, 'Interface');
	}
	c.save('dropbear');
	if (!c.commit('dropbear')) return false;
	spawn('sleep 1; /etc/init.d/dropbear restart');
	return true;
}

function ports() {
	let c = cursor(), wd = read_json(P.etc + '/watchdog.json') ?? {};
	return {
		wan_watchdog: c.get('homectl', 'ports', 'watchdog') == '1',
		watchdog_resets_today: core.wd_today(wd, core.day_key(localtime())),
		eee_off: c.get('homectl', 'ports', 'eee_off') == '1',
		led: c.get('homectl', 'ports', 'led') != '0',
		ssh_lan_only: ssh_lan_only(),
	};
}

/* ---------- 出口核对：经代理内核的 mixed 端口 ---------- */

// homectl.exit.proxy（host:port）可以覆盖；默认读 nikki / OpenClash 的配置
function mixed_proxy() {
	let c = cursor();
	let o = c.get('homectl', 'exit', 'proxy');
	if (o && match(o, /^[A-Za-z0-9.\[\]:-]+:[0-9]{1,5}$/)) return o;
	let p = c.get('nikki', 'mixin', 'mixed_port') ?? c.get('openclash', 'config', 'mixed_port');
	return p && match(p, /^[0-9]{1,5}$/) ? '127.0.0.1:' + p : null;
}

// nikki 的代理端口可能要账号密码（本机请求也要）。写进 0600 的 curl 配置文件，不出现在进程参数里
function proxy_auth_file() {
	let c = cursor(), a = null, f = P.run + '/proxy.curl';
	if (c.get('nikki', 'mixin', 'authentication') == '1')
		c.foreach('nikki', 'authentication', s => { if (!a && s.enabled == '1' && s.username) a = s.username + ':' + (s.password ?? ''); });
	let h = fs.open(f, 'w', 0600);
	h.write(a ? 'proxy-user = "' + replace(replace(a, '\\', '\\\\'), '"', '\\"') + '"\n' : '');
	h.close();
	return f;
}

function exit_cmd(url, out) {
	return join(' ', map(['curl', '-K', proxy_auth_file(), '-s', '-g', '-m', '8', '-o', out + '.body', '-w', '%{http_code}', '-x', 'http://' + mixed_proxy(), url], core.q)) +
		' > ' + core.q(out + '.code') + ' 2>/dev/null';
}

// 后台跑，App 用 exit_result 轮询（rpcd 单线程，不能在插件里等 8 秒）
function exit_start(url) {
	ensure_dirs();
	let id = rand_id(), out = P.run + '/exit-' + id;
	for (let f in fs.lsdir(P.run) ?? []) if (match(f, /^exit-/)) fs.unlink(P.run + '/' + f);
	spawn(exit_cmd(url, out) + '; touch ' + core.q(out + '.done'));
	return id;
}

function exit_result(id) {
	let out = P.run + '/exit-' + id;
	if (!fs.access(out + '.done')) return { done: false };
	return { done: true, code: +trim(fs.readfile(out + '.code') ?? '0'), body: substr(fs.readfile(out + '.body') ?? '', 0, 4000) };
}

// tick 里同步核对一次（tick 是独立进程，可以等）
function exit_now(url) {
	let out = P.run + '/exit-tick';
	run_raw(exit_cmd(url, out));
	let code = +trim(fs.readfile(out + '.code') ?? '0');
	return code >= 200 && code < 300 ? core.parse_exit_ip(fs.readfile(out + '.body')) : null;
}

function exit_cfg() {
	let c = cursor();
	return { url: c.get('homectl', 'exit', 'url') ?? '', expect: c.get('homectl', 'exit', 'expect') ?? '' };
}

/* ---------- 远程通道 ---------- */

function gateway() {
	let c = cursor(), on = c.get('homectl', 'gateway', 'enabled') == '1';
	let url = c.get('homectl', 'gateway', 'url') ?? '', key = c.get('homectl', 'gateway', 'key') ?? '';
	return { enabled: on && !!url && !!key, url, key, running: on && run(['pgrep', '-f', 'dbclient.*/etc/homectl-gateway/key']).code == 0 };
}

return {
	gateway, backup_dir, backups_list, backup_create, backup_read, watchdog_conflict, wan_status, wan_phys, leds, led_apply, eee_apply,
	dropbear_sections, ssh_lan_only, ssh_set_lan_only, ports, mixed_proxy, exit_start, exit_result, exit_now, exit_cfg,
	wan_iface, wan_dev, net_bytes, wan_events, wan_events_save, usage_days, usage_save_day, usage_cfg, set_opts, wan_state,
	thresholds, alerts_list, alerts_save, alert_raise,
	P, ensure_dirs, read_json, write_json, run, run_raw, spawn, logger, rand_id, has_cmd,
	cursor, main_opt, lan, nikki_dscp, flow_offload, clients_cfg, client_save,
	arp, ip_of, nft, table_ok, apply_all, apply_ctl, remove_table, counters,
	CRON_TAG, cron_set, log_list, log_add, txn_load, txn_save, txn_clear,
};
