// rpcd ucode 插件：HomeNet App 的进阶功能（ubus 对象 homectl）。
// 返回统一 { ok: true, data } / { ok: false, code, err }。
// rpcd 按 args 里的示例值校验类型：布尔必须是 JSON 布尔，limit_* / revert_secs / limit 是整数，其余是字符串。
'use strict';

let fs = require('fs');
let core = require('homectl.core');
let sys = require('homectl.sys');
let act = require('homectl.act');
let sub = require('homectl.sub');

function ok(data) { return { ok: true, data }; }
function fail(code, err) { return { ok: false, code, err }; }
function bad(what) { return fail('bad_arg', '参数不对：' + what); }

function filter_args(a) {
	let o = {};
	for (let k, v in a) if (k != 'ubus_rpc_session') o[k] = k == 'url' ? core.mask_url(v) : v;
	return o;
}

// 包一层：异常 → { ok:false }；写操作记一条 syslog（logread -e homectl 可查）
function M(def) {
	return {
		args: def.args ?? {},
		call: function(req) {
			let res, a = req.args ?? {};
			try {
				res = def.call(a);
			} catch (e) {
				res = fail('failed', '内部错误：' + e.message);
			}
			if (def.write)
				sys.logger(sprintf('%s %s => %s', req.info?.method ?? '?', substr(sprintf('%J', filter_args(a)), 0, 200), res?.ok ? 'ok' : res?.code));
			return res;
		},
	};
}

/* ---------- 能力检测 ---------- */

function detect() {
	let feats = ['client-note', 'client-block', 'client-limit', 'client-stats', 'client-policy', 'log',
		'usage', 'history', 'wan-events', 'alerts', 'backup', 'wan-watchdog', 'eee', 'router-led', 'ssh-lan-only', 'exit-check',
		'my-rules', 'scenes', 'tasks', 'subs', 'gateway'];
	let limits = {};
	let l = sys.lan();
	if (!l) {
		limits['client-stats'] = limits['client-limit'] = limits['client-block'] = limits['client-policy'] = '读不到 LAN 网卡或地址（network.lan）';
	} else if (!sys.table_ok()) {
		limits['client-stats'] = '计数表 inet homectl 不存在，执行 /etc/init.d/homectl restart 重建';
	}
	if (sys.flow_offload())
		limits['client-limit'] = '路由器开了流量卸载（firewall 的 flow_offloading），直连流量的限速和统计会失效';
	if (sys.nikki_dscp() == null)
		limits['client-policy'] = '“直连”要靠 nikki 的“绕过 DSCP”（nikki.proxy.bypass_dscp）；没装 nikki 或没设这一项时不能用';
	if (!act.nikki_ok()) limits['my-rules'] = limits['policy-proxy'] = '“我的规则”和“全部代理”目前只支持 nikki（写成 nikki 的规则集）';
	else if (!sys.has_cmd('curl')) limits['my-rules'] = limits['policy-proxy'] = '需要 curl（apk add curl），改规则后要靠它让代理内核重读规则集';
	if (!act.nikki_ok()) limits['subs'] = '订阅管理目前只支持 nikki';
	else if (!sys.has_cmd('curl') || !sys.has_cmd('yq')) limits['subs'] = '需要 curl 和 yq';
	else if (!act.mh_conf()) limits['subs'] = '读不到 nikki 的控制接口（mixin.api_listen），换完订阅没法确认能不能用';
	if (!sys.gateway().enabled) limits['gateway'] = '路由器上没配远程通道（插件 README「远程访问」）';
	if (!sys.wan_dev())
		limits['usage'] = limits['history'] = '找不到 WAN 网卡（network.' + sys.wan_iface() + '），可以在 /etc/config/homectl 里设 wan_iface';
	limits['alert-temp'] = '路由器还读不了 F50 的温度，F50 温度提醒请用“提醒”卡片（这台手机自己检查）';
	let wdc = sys.watchdog_conflict();
	if (wdc) limits['port-watchdog'] = '路由器上已经有别的 WAN 看门狗在跑（crontab：' + substr(wdc, 0, 80) + '），不再开第二个';
	if (!sys.has_cmd('ethtool')) limits['eee'] = '需要 ethtool：apk add ethtool（或 opkg install ethtool）';
	if (!length(sys.leds())) limits['router-led'] = '这台路由器没有可控制的指示灯';
	if (!length(sys.dropbear_sections())) limits['ssh-lan-only'] = '没有 dropbear 配置';
	if (!sys.has_cmd('curl')) limits['exit-check'] = '需要 curl：apk add curl';
	else if (!sys.mixed_proxy()) limits['exit-check'] = '读不到代理内核的 mixed 端口（nikki / OpenClash），可以在 /etc/config/homectl 的 exit 段设 proxy';
	if (limits['exit-check']) limits['alert-exit'] = limits['exit-check'];
	return { features: filter(feats, f => !limits[f]), limits, lan: l };
}

/* ---------- 设备 ---------- */

let rate_cache = { sample: null, rates: {} };

function client_rates() {
	let cur = sys.counters();
	let prev = rate_cache.sample;
	// App 几个页面可能同时刷新：间隔太短时沿用上次的速率，不用很短的窗口算
	if (!prev || cur.at - prev.at >= 1500) {
		rate_cache = { sample: cur, rates: prev ? core.rates(prev, cur) : {} };
	}
	return { cur, rates: rate_cache.rates };
}

function today_with(cur, arp) {
	let st = sys.read_json(sys.P.run + '/today.json') ?? {};
	let out = {};
	for (let mac, v in st.today ?? {}) out[mac] = { up: v.up, down: v.down };
	// 加上距离上次 tick（最多 1 分钟）的增量，不写回
	if (st.last) {
		for (let dir in ['up', 'down'])
			for (let ip, b in cur[dir]) {
				let mac = arp[ip];
				if (!mac || st.last[dir]?.[ip] == null) continue;
				out[mac] ??= { up: 0, down: 0 };
				out[mac][dir] += core.delta(st.last[dir][ip], b);
			}
	}
	return out;
}

function clients_view() {
	let l = sys.lan();
	if (!l) return fail('unsupported', '读不到 LAN 网卡或地址（network.lan）');
	let arp = sys.arp(l.device), ips = sys.ip_of(arp);
	let r = client_rates(), today = today_with(r.cur, arp);
	let by = {};
	for (let c in sys.clients_cfg()) by[c.mac] = c;
	for (let ip, mac in arp) by[mac] ??= { mac, note: null, policy: 'rule', limit_down: 0, limit_up: 0, blocked: false };
	let list = [];
	for (let mac, c in by) {
		let ip = ips[mac];
		push(list, {
			...c, ip: ip ?? null,
			rate: ip && r.rates[ip] ? r.rates[ip] : { up: 0, down: 0 },
			today: today[mac] ?? { up: 0, down: 0 },
		});
	}
	let tx = sys.txn_load();
	return ok({ list, txn: tx ? { id: tx.id, mac: tx.mac, deadline: tx.deadline } : null });
}

function apply_or_fail() {
	let err = sys.apply_ctl();
	return err ? fail('failed', '写防火墙规则失败：' + err) : null;
}

/* ---------- 方法 ---------- */

const methods = {
	info: M({
		call: function() {
			let d = detect();
			return ok({ version: core.VERSION, features: d.features, limits: d.limits, lan: d.lan });
		},
	}),

	clients: M({ call: () => clients_view() }),

	client_set: M({
		write: true,
		args: { mac: 'x', note: 'x', policy: 'rule', proxy_group: 'x', limit_down: 0, limit_up: 0, blocked: true, revert_secs: 0 },
		call: function(a) {
			let mac = core.norm_mac(a.mac);
			if (!mac) return bad('mac');
			let patch = {};
			if (a.note != null) {
				if (a.note != '' && !core.note_ok(a.note)) return bad('备注（1–24 个字，不能有引号和控制字符）');
				patch.note = a.note == '' ? null : a.note;
			}
			if (a.policy != null) {
				if (!core.one_of(a.policy, core.POLICIES)) return bad('policy 只能是 rule/direct/proxy');
				let d = detect();
				if (a.policy == 'direct' && d.limits['client-policy']) return fail('unsupported', d.limits['client-policy']);
				if (a.policy == 'proxy') {
					if (d.limits['policy-proxy']) return fail('unsupported', d.limits['policy-proxy']);
					if (a.proxy_group != null && !core.target_ok(a.proxy_group)) return bad('proxy_group');
					if (a.proxy_group == null && !act.proxy_group()) return bad('第一次设“全部代理”要给 proxy_group（走哪个分组）');
					if (a.proxy_group != null) sys.set_opts('rules', 'rules', { proxy_group: a.proxy_group });
				}
				patch.policy = a.policy;
			}
			for (let k in ['limit_down', 'limit_up']) {
				if (a[k] == null) continue;
				if (!core.kbps_ok(a[k])) return bad(k + '（kbit/s，0 表示不限，最低 64）');
				patch[k] = a[k];
			}
			if (a.blocked != null) {
				if (!core.is_bool(a.blocked)) return bad('blocked');
				patch.blocked = a.blocked;
			}
			let secs = a.revert_secs ?? 0;
			if (secs != 0 && (a.blocked !== true || type(secs) != 'int' || secs < 30 || secs > 3600))
				return bad('revert_secs（只用于暂停，30–3600 秒）');
			if (!length(patch)) return bad('没有要改的项');

			let tx = sys.txn_load();
			if (secs && tx) return fail('busy', '还有一项暂停在等确认');
			if (tx && tx.mac == mac && patch.blocked === false) sys.txn_clear();

			let saved = sys.client_save(mac, patch);
			if (!saved) return fail('failed', '写 uci 失败');
			let e = apply_or_fail();
			if (e) return e;
			// “全部代理”的设备进出时更新按源地址的规则集
			let rr = patch.policy != null && act.nikki_ok() ? act.rules_refresh() : null;
			if (!secs) return ok({ client: saved, rules_pending: rr?.pending ?? false });

			let id = sys.rand_id(), deadline = time() + secs;
			sys.txn_save({ id, mac, deadline, secs });
			sys.spawn('sleep ' + secs + '; ' + sys.P.libexec + '/txn-expire ' + id);
			return ok({ client: saved, txn: { id, secs, deadline } });
		},
	}),

	txn_confirm: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.txn_id_ok(a.id)) return bad('id');
			let tx = sys.txn_load();
			if (!tx || tx.id != a.id) return fail('no_txn', '这项改动已经结束了（可能已自动恢复）');
			sys.txn_clear();
			return ok({ id: a.id });
		},
	}),

	txn_revert: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.txn_id_ok(a.id)) return bad('id');
			let tx = sys.txn_load();
			if (!tx || tx.id != a.id) return fail('no_txn', '这项改动已经结束了（可能已自动恢复）');
			sys.txn_clear();
			if (!sys.client_save(tx.mac, { blocked: false })) return fail('failed', '写 uci 失败');
			return apply_or_fail() ?? ok({ id: a.id });
		},
	}),

	log: M({
		args: { limit: 50 },
		call: function(a) {
			let n = core.clamp_int(a.limit, 1, core.LOG_MAX, 50);
			return ok(slice(sys.log_list(), 0, n));
		},
	}),

	usage: M({
		call: function() {
			let t = localtime(), cfg = sys.usage_cfg(), days = sys.usage_days();
			let today = sys.wan_state().today ?? 0;
			return ok({
				daily: core.month_daily(days, t, today),
				quota_mb: cfg.quota_mb, reset_day: cfg.reset_day, day_mb: cfg.day_mb,
				cycle_start: core.cycle_start(t, cfg.reset_day),
				cycle_used: core.cycle_used(days, t, cfg.reset_day, today),
			});
		},
	}),

	usage_set: M({
		write: true,
		args: { quota_mb: 0, reset_day: 1, day_mb: 0 },
		call: function(a) {
			if (type(a.quota_mb) != 'int' || a.quota_mb < 0 || a.quota_mb > 1000000000) return bad('quota_mb（MB，0 表示不设套餐）');
			if (type(a.reset_day) != 'int' || a.reset_day < 1 || a.reset_day > 31) return bad('reset_day（1–31）');
			if (a.day_mb != null && (type(a.day_mb) != 'int' || a.day_mb < 0 || a.day_mb > 100000000)) return bad('day_mb（MB，0 表示没有每日限额）');
			let v = { quota_mb: a.quota_mb, reset_day: a.reset_day };
			if (a.day_mb != null) v.day_mb = a.day_mb;
			return sys.set_opts('usage', 'usage', v) ? ok(sys.usage_cfg()) : fail('failed', '写 uci 失败');
		},
	}),

	history: M({
		args: { range: 'h' },
		call: function(a) {
			if (!core.one_of(a.range, ['h', 'd'])) return bad('range 只能是 h（1 小时）或 d（24 小时）');
			let h = sys.read_json(sys.P.run + '/hist.json') ?? [], now = time();
			return ok(a.range == 'h' ? core.hist_view(h, now - 3600, now, 60) : core.hist_view(h, now - 86400, now, 48));
		},
	}),

	wan_events: M({ call: () => ok(core.events_prune(sys.wan_events(), time(), 86400)) }),

	alerts: M({ call: () => ok(sys.alerts_list()) }),

	alerts_read: M({
		write: true,
		call: function() {
			let l = sys.alerts_list();
			for (let x in l) x.unread = false;
			return sys.alerts_save(l) ? ok(true) : fail('failed', '写文件失败');
		},
	}),

	thresholds: M({ call: () => ok(sys.thresholds()) }),

	thresholds_set: M({
		write: true,
		args: { temp: 60, quota: 80, wan: 10, key_exit: true, webhook: 'x' },
		call: function(a) {
			let v = {};
			for (let k, r in { temp: [30, 95], quota: [0, 100], wan: [0, 120] }) {
				if (a[k] == null) continue;
				if (type(a[k]) != 'int' || a[k] < r[0] || a[k] > r[1]) return bad(k + '（' + r[0] + '–' + r[1] + '）');
				v[k] = a[k];
			}
			if (a.key_exit != null) {
				if (!core.is_bool(a.key_exit)) return bad('key_exit');
				v.key_exit = a.key_exit ? '1' : '0';
			}
			if (a.webhook != null) {
				if (a.webhook != '' && !core.webhook_ok(a.webhook)) return bad('webhook（http/https 地址，不能有空格、引号和 shell 字符）');
				v.webhook = a.webhook;
			}
			if (!length(v)) return bad('没有要改的项');
			return sys.set_opts('alerts', 'alerts', v) ? ok(sys.thresholds()) : fail('failed', '写 uci 失败');
		},
	}),

	backups: M({ call: () => ok(sys.backups_list()) }),

	backup_create: M({
		write: true,
		call: function() {
			let r = sys.backup_create('backup');
			return r.err ? fail('failed', '备份失败：' + r.err) : ok({ id: r.id, list: sys.backups_list() });
		},
	}),

	backup_read: M({
		args: { id: 'x', offset: 0 },
		call: function(a) {
			if (!core.backup_id_ok(a.id)) return bad('id');
			if (type(a.offset) != 'int' || a.offset < 0) return bad('offset');
			let r = sys.backup_read(a.id, a.offset);
			return r ? ok(r) : fail('not_found', '没有这份备份');
		},
	}),

	backup_delete: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.backup_id_ok(a.id)) return bad('id');
			return fs.unlink(sys.backup_dir() + '/' + a.id) ? ok(sys.backups_list()) : fail('not_found', '没有这份备份');
		},
	}),

	// 恢复前先自动备份一份当前配置；路由器随后重启
	backup_restore: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.backup_id_ok(a.id) || !fs.access(sys.backup_dir() + '/' + a.id)) return fail('not_found', '没有这份备份');
			let pre = sys.backup_create('auto');
			if (pre.err) return fail('failed', '恢复前备份当前配置失败：' + pre.err);
			sys.log_add({ status: 'ok', action: '恢复配置备份 ' + a.id, detail: '恢复前已备份为 ' + pre.id + '，路由器即将重启' });
			// 解包有个别文件失败（比如被占用）也重启，让已恢复的配置生效
			sys.spawn('sleep 2; sysupgrade -r ' + core.q(sys.backup_dir() + '/' + a.id) + '; sleep 1; reboot');
			return ok({ id: a.id, before: pre.id });
		},
	}),

	ports: M({ call: () => ok(sys.ports()) }),

	port_set: M({
		write: true,
		args: { key: 'led', on: true },
		call: function(a) {
			if (!core.one_of(a.key, ['wan_watchdog', 'eee_off', 'led', 'ssh_lan_only'])) return bad('key');
			if (!core.is_bool(a.on)) return bad('on');
			let d = detect(), lim = { wan_watchdog: 'port-watchdog', eee_off: 'eee', led: 'router-led', ssh_lan_only: 'ssh-lan-only' }[a.key];
			if (d.limits[lim] && !(a.key == 'wan_watchdog' && !a.on)) return fail('unsupported', d.limits[lim]);
			if (a.key == 'wan_watchdog') {
				if (!sys.set_opts('ports', 'ports', { watchdog: a.on ? '1' : '0' })) return fail('failed', '写 uci 失败');
			} else if (a.key == 'eee_off') {
				let err = sys.eee_apply(a.on);
				if (err) return fail('failed', err);
				sys.set_opts('ports', 'ports', { eee_off: a.on ? '1' : '0' });
			} else if (a.key == 'led') {
				sys.led_apply(a.on);
				sys.set_opts('ports', 'ports', { led: a.on ? '1' : '0' });
			} else if (!sys.ssh_set_lan_only(a.on)) return fail('failed', '写 dropbear 配置失败');
			return ok(sys.ports());
		},
	}),

	exit_start: M({
		args: { url: 'x' },
		call: function(a) {
			let d = detect();
			if (d.limits['exit-check']) return fail('unsupported', d.limits['exit-check']);
			if (!core.webhook_ok(a.url)) return bad('url（http/https 地址）');
			return ok({ id: sys.exit_start(a.url) });
		},
	}),

	exit_result: M({
		args: { id: 'x' },
		call: function(a) {
			if (!core.txn_id_ok(a.id)) return bad('id');
			return ok(sys.exit_result(a.id));
		},
	}),

	// 路由器每 10 分钟核对一次重点线路出口（打开“出口变化”提醒时由 App 写入）；url 为空表示不核对
	exit_set: M({
		write: true,
		args: { url: 'x', expect: 'x' },
		call: function(a) {
			if (a.url != '' && !core.webhook_ok(a.url)) return bad('url');
			if (a.url != '' && !core.ip_like(a.expect)) return bad('expect（期望的出口 IP）');
			return sys.set_opts('exit', 'exit', { url: a.url, expect: a.url == '' ? '' : a.expect }) ? ok(sys.exit_cfg()) : fail('failed', '写 uci 失败');
		},
	}),

	rules: M({ call: () => ok({ list: act.rules_list(), ...act.rules_status(), proxy_group: act.proxy_group() }) }),

	rule_add: M({
		write: true,
		args: { domain: 'x', target: 'x' },
		call: function(a) {
			let d = detect();
			if (d.limits['my-rules']) return fail('unsupported', d.limits['my-rules']);
			let dom = core.norm_domain(a.domain);
			if (!dom) return bad('domain（域名或网址）');
			if (!core.target_ok(a.target)) return bad('target（分组名，不能有逗号）');
			if (!act.rules_save(dom, a.target)) return fail('failed', '写 uci 失败');
			let r = act.rules_refresh();
			return ok({ domain: dom, pending: r.pending, errors: r.errors ?? [] });
		},
	}),

	rule_del: M({
		write: true,
		args: { domain: 'x' },
		call: function(a) {
			let dom = core.norm_domain(a.domain);
			if (!dom || !act.rules_remove(dom)) return fail('not_found', '没有这条规则');
			let r = act.rules_refresh();
			return ok({ domain: dom, pending: r.pending, errors: r.errors ?? [] });
		},
	}),

	// 把规则集写进 nikki 配置并重启 nikki：所有经代理的连接会断开几秒。只在规则集的名字或目标变了时需要
	rules_apply: M({
		write: true,
		args: { confirm: true },
		call: function(a) {
			if (a.confirm !== true) return fail('need_confirm', '会重启代理内核，所有经代理的连接会断开几秒，要 confirm:true');
			let err = act.rules_apply_nikki();
			if (err) return fail('failed', err);
			sys.log_add({ status: 'ok', action: '我的规则写进代理配置', detail: '重启 nikki' });
			sys.spawn('sleep 1; /etc/init.d/nikki restart');
			return ok(act.rules_status());
		},
	}),

	subs: M({ call: () => act.nikki_ok() ? ok(sub.view()) : fail('unsupported', '订阅管理目前只支持 nikki') }),

	// 切到某个订阅 / 换地址 / 新增并切过去 / 更新：立即返回，App 轮询 subs 的 job。内容有变化时会重启 nikki
	sub_use: M({
		write: true,
		args: { id: 'x', name: 'x', url: 'x', confirm: true },
		call: function(a) {
			let d = detect();
			if (d.limits['subs']) return fail('unsupported', d.limits['subs']);
			let id = a.id ?? '', url = a.url ?? '', name = a.name ?? '';
			if (id != '' && (!core.sub_id_ok(id) || sys.cursor().get('nikki', id) != 'subscription')) return bad('id');
			if (url == '' && id == '') return bad('url');
			if (url != '' && !core.sub_url_ok(url)) return bad('url（http / https 的订阅地址）');
			if (name != '' && !core.note_ok(name)) return bad('name（1–24 个字）');
			if (a.confirm !== true) return fail('need_confirm', '会重启代理内核，所有经代理的连接会断开十几秒，要 confirm:true');
			let err = sub.start({ id, name, url });
			return err ? fail('failed', err) : ok(sub.view());
		},
	}),

	sub_del: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.sub_id_ok(a.id)) return bad('id');
			let err = sub.remove(a.id);
			return err ? fail('failed', err) : ok(sub.view());
		},
	}),

	// 远程通道的地址和密钥：App 在家里拿一次，存进手机的 Keystore。ACL 里归到写权限，只读账号拿不到
	gateway: M({ call: () => ok(sys.gateway()) }),

	scenes: M({ call: () => ok({ list: act.scenes_list(), active: sys.main_opt('active_scene', '') }) }),

	scene_save: M({
		write: true,
		args: { id: 'x', name: 'x', desc: 'x', icon: 'x', hazard: true, steps: [] },
		call: function(a) {
			let id = a.id ?? '';
			if (id != '' && (!core.task_id_ok(id) || substr(id, 0, 2) != 's_')) return bad('id');
			if (!core.note_ok(a.name)) return bad('name（1–24 个字）');
			if (a.desc != null && (type(a.desc) != 'string' || length(a.desc) > 160 || core.has_ctrl(join(' ', split(a.desc, '\n'))))) return bad('desc');
			if (!core.one_of(a.icon ?? 'spark', ['home', 'spark', 'bolt', 'leaf', 'warn'])) return bad('icon');
			if (type(a.steps) != 'array' || !length(a.steps) || length(a.steps) > 20) return bad('steps（1–20 步）');
			for (let st in a.steps) if (!core.scene_step_ok(st)) return bad('步骤：' + st);
			id ||= 's_' + sys.rand_id();
			let c = sys.cursor();
			c.set('homectl', id, 'scene');
			c.set('homectl', id, 'name', a.name);
			c.set('homectl', id, 'desc', a.desc ?? '');
			c.set('homectl', id, 'icon', a.icon ?? 'spark');
			c.set('homectl', id, 'hazard', a.hazard ? '1' : '0');
			c.set('homectl', id, 'step', a.steps);
			c.save('homectl');
			return c.commit('homectl') ? ok({ id, list: act.scenes_list() }) : fail('failed', '写 uci 失败');
		},
	}),

	scene_del: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.task_id_ok(a.id)) return bad('id');
			let c = sys.cursor();
			if (c.get('homectl', a.id) != 'scene') return fail('not_found', '没有这个场景');
			c.delete('homectl', a.id);
			for (let t in act.tasks_list()) if (t.action == 'scene:' + a.id) c.delete('homectl', t.id);
			c.save('homectl');
			c.commit('homectl');
			act.cron_sync();
			return ok(act.scenes_list());
		},
	}),

	scene_apply: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.task_id_ok(a.id)) return bad('id');
			let r = act.scene_run(a.id);
			if (r.err) return fail('not_found', r.err);
			return length(r.errors) ? fail('failed', join('；', r.errors)) : ok({ id: a.id });
		},
	}),

	tasks: M({ call: () => ok(act.tasks_list()) }),

	task_save: M({
		write: true,
		args: { id: 'x', name: 'x', schedule: 'x', cron: 'x', icon: 'x', action: 'x', enabled: true },
		call: function(a) {
			let id = a.id ?? '';
			if (id != '' && (!core.task_id_ok(id) || substr(id, 0, 2) != 't_')) return bad('id');
			if (!core.note_ok(a.name)) return bad('name（1–24 个字）');
			if (!core.cron_ok(a.cron)) return bad('cron（5 段的 cron 表达式）');
			if (!core.task_action_ok(a.action)) return bad('action');
			if (a.schedule != null && (type(a.schedule) != 'string' || length(a.schedule) > 80 || core.has_ctrl(a.schedule))) return bad('schedule');
			if (!core.one_of(a.icon ?? 'sync', ['sync', 'moon', 'power', 'gauge', 'cell', 'spark', 'leaf'])) return bad('icon');
			id ||= 't_' + sys.rand_id();
			let c = sys.cursor();
			c.set('homectl', id, 'task');
			for (let k, v in { name: a.name, schedule: a.schedule ?? '', cron: a.cron, icon: a.icon ?? 'sync', action: a.action, enabled: a.enabled === false ? '0' : '1' })
				c.set('homectl', id, k, v);
			c.save('homectl');
			if (!c.commit('homectl')) return fail('failed', '写 uci 失败');
			act.cron_sync();
			return ok({ id, list: act.tasks_list() });
		},
	}),

	task_enable: M({
		write: true,
		args: { id: 'x', on: true },
		call: function(a) {
			if (!core.task_id_ok(a.id) || sys.cursor().get('homectl', a.id) != 'task') return fail('not_found', '没有这个任务');
			if (!core.is_bool(a.on)) return bad('on');
			sys.set_opts(a.id, 'task', { enabled: a.on ? '1' : '0' });
			act.cron_sync();
			return ok(act.tasks_list());
		},
	}),

	task_del: M({
		write: true,
		args: { id: 'x' },
		call: function(a) {
			if (!core.task_id_ok(a.id) || sys.cursor().get('homectl', a.id) != 'task') return fail('not_found', '没有这个任务');
			let c = sys.cursor();
			c.delete('homectl', a.id);
			c.save('homectl');
			c.commit('homectl');
			act.cron_sync();
			return ok(act.tasks_list());
		},
	}),

	log_add: M({
		args: { status: 'ok', action: 'x', detail: 'x' },
		call: function(a) {
			let e = { status: a.status, action: a.action, detail: a.detail ?? '' };
			if (!core.log_entry_ok(e)) return bad('status/action/detail');
			return sys.log_add(e) ? ok(true) : fail('failed', '写日志失败');
		},
	}),
};

return { homectl: methods };
