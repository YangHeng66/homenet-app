// homectl 纯函数：参数校验、nft 规则生成、计数换算、日志裁剪。不碰文件、网络和进程，单测直接测这里。
'use strict';

const VERSION = '0.2.0';

function q(s) { return "'" + replace('' + s, "'", "'\\''") + "'"; }

/* ---------- 参数校验（系统边界，一律白名单） ---------- */

function is_bool(v) { return type(v) == 'bool'; }

function one_of(v, list) { return type(v) == 'string' && (v in list); }

// "aa-bb-cc-dd-ee-ff" / "AA:BB:..." → "AA:BB:CC:DD:EE:FF"；不合法返回 null
function norm_mac(s) {
	if (type(s) != 'string') return null;
	let m = uc(replace(trim(s), /-/g, ':'));
	return match(m, /^([0-9A-F]{2}:){5}[0-9A-F]{2}$/) ? m : null;
}

// uci 段名只能是 [A-Za-z0-9_]
function mac_section(mac) { return 'c_' + lc(replace(mac, /:/g, '')); }

// 按 UTF-8 解码后的字符数；非法序列返回 -1
function utf8_len(s) {
	let n = 0, i = 0, l = length(s);
	while (i < l) {
		let c = ord(s, i), k = c < 0x80 ? 1 : (c >> 5) == 6 ? 2 : (c >> 4) == 14 ? 3 : (c >> 3) == 30 ? 4 : 0;
		if (!k || i + k > l) return -1;
		for (let j = 1; j < k; j++) if ((ord(s, i + j) >> 6) != 2) return -1;
		i += k; n++;
	}
	return n;
}

// 控制字符（< 0x20 和 0x7f）；POSIX 正则里写不了 NUL，逐字节判断
function has_ctrl(s) {
	for (let i = 0; i < length(s); i++) {
		let c = ord(s, i);
		if (c < 32 || c == 127) return true;
	}
	return false;
}

// 设备备注：允许中文，1–24 个字符，不允许控制字符和引号（会写进 uci 和日志）
function note_ok(s) {
	if (type(s) != 'string') return false;
	let n = utf8_len(s);
	return n >= 1 && n <= 24 && !has_ctrl(s) && !match(s, /["'`\\]/) && trim(s) == s;
}

function ipv4_ok(s) {
	if (type(s) != 'string') return false;
	let m = match(s, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);
	if (!m) return false;
	for (let i = 1; i <= 4; i++) if (+m[i] > 255) return false;
	return true;
}

function ifname_ok(s) { return type(s) == 'string' && match(s, /^[A-Za-z0-9._@-]{1,15}$/) != null; }

function clamp_int(v, lo, hi, dflt) {
	if (type(v) != 'int') return dflt;
	return v < lo ? lo : v > hi ? hi : v;
}

// 限速 kbit/s：0 = 不限，最低 64，最高 10 Gbit/s
function kbps_ok(v) { return type(v) == 'int' && (v == 0 || (v >= 64 && v <= 10000000)); }

const POLICIES = ['rule', 'direct', 'proxy'];

/* ---------- 地址换算 ---------- */

function ip2int(s) {
	let p = split(s, '.');
	return (((+p[0]) << 24) | ((+p[1]) << 16) | ((+p[2]) << 8) | (+p[3])) & 0xffffffff;
}

function int2ip(n) { return sprintf('%d.%d.%d.%d', (n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255); }

function mask_bits(mask) {
	if (match(mask, /^[0-9]{1,2}$/)) return +mask;
	if (!ipv4_ok(mask)) return null;
	let n = ip2int(mask), b = 0;
	while (b < 32 && (n >> (31 - b)) & 1) b++;
	return b;
}

// network.lan 的 ipaddr（可能是 "192.168.1.1/24"）+ netmask → { ip, cidr }
function lan_net(ipaddr, netmask) {
	if (type(ipaddr) == 'array') ipaddr = ipaddr[0];
	if (type(ipaddr) != 'string') return null;
	let m = match(ipaddr, /^([0-9.]+)(\/([0-9]{1,2}))?$/);
	if (!m || !ipv4_ok(m[1])) return null;
	let bits = m[3] != null ? +m[3] : mask_bits(netmask ?? '255.255.255.0');
	if (bits == null || bits < 8 || bits > 30) return null;
	let mask = bits == 0 ? 0 : (0xffffffff << (32 - bits)) & 0xffffffff;
	return { ip: m[1], cidr: int2ip(ip2int(m[1]) & mask) + '/' + bits };
}

// /proc/net/arp → { ip: mac }（只取指定网卡、MAC 非全 0 的）
function parse_arp(text, dev) {
	let out = {};
	for (let l in split(text ?? '', '\n')) {
		let f = split(trim(l), /\s+/);
		if (length(f) < 6 || f[5] != dev || !ipv4_ok(f[0])) continue;
		let mac = norm_mac(f[3]);
		if (mac && mac != '00:00:00:00:00:00') out[f[0]] = mac;
	}
	return out;
}

/* ---------- nft ----------
 * 自己的表 inet homectl，和 fw4、nikki 的表互不影响：
 *   pre  (prerouting, mangle-20)：从 LAN 进来的包。发给路由器 LAN 地址的和广播放行（不依赖 kmod-nft-fib）；暂停的设备丢弃；按源地址计上行；
 *        上行限速；分流“直连”的设备打上 nikki 认的绕过 DSCP（要早于 nikki 的 dstnat / mangle）。
 *   post (postrouting, 300)：发往 LAN 的包，在 srcnat 之后，地址已经还原成真实地址。按目的地址计下行；下行限速。
 * 计数放在动态集合里；改设置只重写 ctl_up / ctl_down / 两个 MAC 集合，计数不清零。
 */

function nft_table(lan) {
	return join('\n', [
		'table inet homectl {',
		'\tset up4 { type ipv4_addr; flags dynamic, timeout; counter; size 1024; timeout 1d; }',
		'\tset down4 { type ipv4_addr; flags dynamic, timeout; counter; size 1024; timeout 1d; }',
		'\tset blocked { type ether_addr; }',
		'\tset direct { type ether_addr; }',
		'\tchain pre { type filter hook prerouting priority mangle - 20; policy accept; iifname "' + lan.device + '" jump lan_in; }',
		'\tchain post { type filter hook postrouting priority 300; policy accept; oifname "' + lan.device + '" jump lan_out; }',
		'\tchain lan_in {',
		'\t\tip daddr ' + lan.ip + ' return',
		'\t\tmeta pkttype { broadcast, multicast } return',
		'\t\tether saddr @blocked drop',
		'\t\tip saddr ' + lan.cidr + ' update @up4 { ip saddr }',
		'\t\tjump ctl_up',
		'\t}',
		'\tchain lan_out {',
		'\t\tip saddr ' + lan.ip + ' return',
		'\t\tip daddr ' + lan.cidr + ' update @down4 { ip daddr }',
		'\t\tjump ctl_down',
		'\t}',
		'\tchain ctl_up { }',
		'\tchain ctl_down { }',
		'}',
		'',
	]);
}

// kbit/s → nft 的 kbytes/second，突发给 1 秒的量（太小 TCP 会抖得很厉害）
function nft_rate(kbps) {
	let kB = int((kbps + 7) / 8);
	if (kB < 1) kB = 1;
	return 'limit rate over ' + kB + ' kbytes/second burst ' + kB + ' kbytes drop';
}

/*
 * 只重写会变的部分。clients: [{ mac, ip?, policy, limit_down, limit_up, blocked }]
 * dscp: nikki 的 bypass_dscp（整数），没有就不能“直连”。
 */
function nft_ctl(clients, dscp) {
	let o = [
		'flush chain inet homectl ctl_up',
		'flush chain inet homectl ctl_down',
		'flush set inet homectl blocked',
		'flush set inet homectl direct',
	];
	let blocked = [], direct = [];
	for (let c in clients) {
		if (c.blocked) push(blocked, lc(c.mac));
		if (c.policy == 'direct' && dscp != null) push(direct, lc(c.mac));
		if (c.limit_up > 0) push(o, 'add rule inet homectl ctl_up ether saddr ' + lc(c.mac) + ' ' + nft_rate(c.limit_up));
		if (c.limit_down > 0 && c.ip) push(o, 'add rule inet homectl ctl_down ip daddr ' + c.ip + ' ' + nft_rate(c.limit_down));
	}
	if (length(blocked)) push(o, 'add element inet homectl blocked { ' + join(', ', blocked) + ' }');
	if (length(direct)) {
		push(o, 'add element inet homectl direct { ' + join(', ', direct) + ' }');
		push(o, 'add rule inet homectl ctl_up ether saddr @direct ip dscp set ' + dscp);
		push(o, 'add rule inet homectl ctl_up ether saddr @direct ip6 dscp set ' + dscp);
	}
	return join('\n', o) + '\n';
}

// nft -j list set 的输出 → { ip: bytes }
function parse_set_counters(js) {
	let out = {};
	for (let item in js?.nftables ?? []) {
		for (let e in item?.set?.elem ?? []) {
			let el = e?.elem;
			if (type(el?.val) == 'string' && el?.counter) out[el.val] = el.counter.bytes ?? 0;
		}
	}
	return out;
}

// nikki 的 bypass_dscp 可能是 "4"、"4 46"、数组；取第一个合法值
function pick_dscp(v) {
	for (let x in (type(v) == 'array' ? v : split(v ?? '', /\s+/)))
		if (match(x, /^[0-9]{1,2}$/) && +x <= 63) return +x;
	return null;
}

/* ---------- 计数换算 ---------- */

// 两次计数之间的增量；计数变小（表被重建、元素过期）时把当前值当作增量
function delta(prev, cur) {
	if (prev == null) return 0;
	return cur >= prev ? cur - prev : cur;
}

// 速率（字节/秒）：prev/cur 是 { at: 毫秒, up: {ip: bytes}, down: {ip: bytes} }
function rates(prev, cur) {
	let out = {};
	let dt = prev ? (cur.at - prev.at) / 1000 : 0;
	for (let dir in ['up', 'down']) {
		for (let ip, b in cur[dir] ?? {}) {
			out[ip] ??= { up: 0, down: 0 };
			if (dt >= 0.5 && prev[dir]?.[ip] != null) out[ip][dir] = int(delta(prev[dir][ip], b) / dt);
		}
	}
	return out;
}

/*
 * 把一次采样累加到今日用量。state: { day, last: {up:{ip:b}, down:{ip:b}}, today: {mac: {up, down}} }
 * arp: { ip: mac }。跨天时 today 清零，返回值的 rolled 带上昨天的数据给流量日历用。
 */
function accumulate(state, sample, arp, day) {
	state ??= {};
	let rolled = null;
	if (state.day != null && state.day != day) {
		rolled = { day: state.day, today: state.today ?? {} };
		state.today = {};
	}
	state.day = day;
	state.today ??= {};
	for (let dir in ['up', 'down']) {
		for (let ip, b in sample[dir] ?? {}) {
			let d = delta(state.last?.[dir]?.[ip], b), mac = arp[ip];
			if (!mac || d <= 0) continue;
			state.today[mac] ??= { up: 0, down: 0 };
			state.today[mac][dir] += d;
		}
	}
	state.last = { up: sample.up ?? {}, down: sample.down ?? {} };
	return rolled;
}

function day_key(t) { return sprintf('%04d-%02d-%02d', t.year, t.mon, t.mday); }

/* ---------- 日志 ---------- */

const LOG_MAX = 200;
const LOG_STATUS = ['ok', 'rb', 'err'];

function log_entry_ok(e) {
	return type(e) == 'object' && one_of(e.status, LOG_STATUS) &&
		type(e.action) == 'string' && length(e.action) >= 1 && length(e.action) <= 200 &&
		type(e.detail ?? '') == 'string' && length(e.detail ?? '') <= 300 &&
		!has_ctrl(e.action + (e.detail ?? ''));
}

// 新的在前，最多 LOG_MAX 条
function log_push(list, e) {
	list = [e, ...(type(list) == 'array' ? list : [])];
	return length(list) > LOG_MAX ? slice(list, 0, LOG_MAX) : list;
}

/* ---------- 事务（本机暂停这类“到点自动恢复”的改动） ---------- */

function txn_id_ok(s) { return type(s) == 'string' && match(s, /^[0-9a-f]{12}$/) != null; }

/* ---------- WAN 流量日历 ---------- */

// st: { last: rx+tx, day, today }。返回跨天时的 { day, bytes }
function usage_add(st, rx, tx, day) {
	let cur = rx + tx, rolled = null;
	if (st.day != null && st.day != day) {
		rolled = { day: st.day, bytes: st.today ?? 0 };
		st.today = 0;
	}
	st.day = day;
	st.today = (st.today ?? 0) + delta(st.last, cur);
	st.last = cur;
	return rolled;
}

function days_in(year, mon) {
	if (mon == 2) return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28;
	return mon in [4, 6, 9, 11] ? 30 : 31;
}

function ymd(y, m, d) { return sprintf('%04d-%02d-%02d', y, m, d); }

// days: { 'YYYY-MM-DD': bytes }（不含今天）；t: localtime()；today: 今天到现在的用量
function month_daily(days, t, today) {
	let out = [];
	for (let d = 1; d < t.mday; d++) push(out, days[ymd(t.year, t.mon, d)] ?? 0);
	push(out, today);
	return out;
}

// 每月 reset 号重置；月份没有那一天时用月底
function cycle_start(t, reset) {
	let r = reset < 1 ? 1 : reset > 31 ? 31 : reset;
	let here = r > days_in(t.year, t.mon) ? days_in(t.year, t.mon) : r;
	if (t.mday >= here) return ymd(t.year, t.mon, here);
	let y = t.mon == 1 ? t.year - 1 : t.year, m = t.mon == 1 ? 12 : t.mon - 1;
	return ymd(y, m, r > days_in(y, m) ? days_in(y, m) : r);
}

function cycle_used(days, t, reset, today) {
	let from = cycle_start(t, reset), sum = today;
	for (let k, v in days) if (k >= from) sum += v;
	return sum;
}

/* ---------- 速率历史（每分钟一个点，留 24 小时） ---------- */

const HIST_MAX = 1440;

function hist_push(h, ts, down, up) {
	push(h, [ts, down, up]);
	return length(h) > HIST_MAX ? slice(h, length(h) - HIST_MAX) : h;
}

// (to - n*step, to] 分成 n 段（每段 step 秒），每段取平均；没有采样的段为 0
function hist_view(h, from, to, n) {
	let step = int((to - from) / n);
	if (step < 1) step = 1;
	let sd = [], su = [], cnt = [];
	for (let i = 0; i < n; i++) { push(sd, 0); push(su, 0); push(cnt, 0); }
	for (let p in h) {
		// 从 to 往回数段：最新的一点总落在最后一段
		if (p[0] > to) continue;
		let i = n - 1 - int((to - p[0]) / step);
		if (i < 0) continue;
		sd[i] += p[1]; su[i] += p[2]; cnt[i]++;
	}
	for (let i = 0; i < n; i++) if (cnt[i]) { sd[i] = int(sd[i] / cnt[i]); su[i] = int(su[i] / cnt[i]); }
	return { to, step, down: sd, up: su };
}

function events_prune(list, now, keep) { return filter(list ?? [], x => x > now - keep); }

/* ---------- 告警（由每分钟的 tick 判定，手机关了也在跑） ---------- */

const ALERT_MAX = 50;

// st 记住每项的状态，只在状态变化时出告警。ctx: { quota_pct, cycle, wan_hour }
function alerts_eval(st, ctx, th) {
	let out = [];
	if (ctx.quota_pct != null && th.quota > 0 && ctx.quota_pct >= th.quota && st.quota_cycle != ctx.cycle) {
		st.quota_cycle = ctx.cycle;
		push(out, { key: 'quota', level: 'warn', title: '月流量已用 ' + int(ctx.quota_pct) + '%', detail: '提醒门限 ' + th.quota + '%' });
	}
	// 每日限额（随身 Wi-Fi 常见的“日限 N GB”）：到提醒门限一次、用满一次，每天重新算
	if (ctx.day_pct != null) {
		if (th.quota > 0 && th.quota < 100 && ctx.day_pct >= th.quota && st.day_warn != ctx.day) {
			st.day_warn = ctx.day;
			push(out, { key: 'day', level: 'warn', title: '今天的流量已用 ' + int(ctx.day_pct) + '%', detail: '每日限额的提醒门限 ' + th.quota + '%' });
		}
		if (ctx.day_pct >= 100 && st.day_full != ctx.day) {
			st.day_full = ctx.day;
			push(out, { key: 'day-full', level: 'bad', title: '今天的流量已到每日限额', detail: '超出后可能被限速或停网' });
		}
	}
	if (th.wan > 0 && ctx.wan_hour != null) {
		if (!st.wan_bad && ctx.wan_hour >= th.wan) {
			st.wan_bad = true;
			push(out, { key: 'wan', level: 'bad', title: 'WAN 口 1 小时内断开 ' + ctx.wan_hour + ' 次', detail: '可能是网线、上游设备或线路问题' });
		} else if (st.wan_bad && ctx.wan_hour == 0) {
			st.wan_bad = false;
			push(out, { key: 'wan', level: 'ok', title: 'WAN 口恢复稳定', detail: '最近 1 小时没有断开' });
		}
	}
	// 重点线路出口：没核对到（exit_ip 为 null）时保持原状态
	if (ctx.exit_expect && ctx.exit_ip) {
		if (!st.exit_bad && ctx.exit_ip != ctx.exit_expect) {
			st.exit_bad = true;
			push(out, { key: 'exit', level: 'bad', title: '重点线路出口变成了 ' + ctx.exit_ip, detail: '期望 ' + ctx.exit_expect });
		} else if (st.exit_bad && ctx.exit_ip == ctx.exit_expect) {
			st.exit_bad = false;
			push(out, { key: 'exit', level: 'ok', title: '重点线路出口恢复正常', detail: ctx.exit_ip });
		}
	}
	return out;
}

/* ---------- 出口核对：经代理内核的 mixed 端口请求核对地址，从响应里取 IP ---------- */

function ip_like(s) { return type(s) == 'string' && length(s) >= 3 && length(s) <= 45 && match(s, /^[0-9a-fA-F.:]+$/) != null && match(s, /[.:]/) != null; }

function parse_exit_ip(body) {
	let t = trim(body ?? '');
	let j = null;
	try { j = json(t); } catch (e) { }
	if (type(j) == 'object') {
		for (let k in ['ip', 'query', 'origin', 'ip_addr']) if (ip_like(j[k])) return j[k];
		return null;
	}
	for (let l in split(t, '\n')) {
		let m = match(trim(l), /^ip=(.+)$/);
		if (m && ip_like(m[1])) return m[1];
	}
	return ip_like(t) ? t : null;
}

/* ---------- 配置备份 ---------- */

function backup_id_ok(s) {
	return type(s) == 'string' && length(s) <= 100 && match(s, /^[A-Za-z0-9][A-Za-z0-9._-]*\.tar\.gz$/) != null && index(s, '..') < 0;
}

// prefix: backup（手动）/ auto（自动、恢复前）
function backup_name(prefix, host, t) {
	let h = replace(host ?? 'router', /[^A-Za-z0-9-]/g, '-');
	return sprintf('%s-%s-%04d%02d%02d-%02d%02d.tar.gz', prefix, substr(h, 0, 32), t.year, t.mon, t.mday, t.hour, t.min);
}

/* ---------- WAN 看门狗（每分钟一拍，不在 tick 里睡眠） ----------
 * 拿到 IP 但网关连续 3 拍 ping 不通，或一直拿不到 IP 超过 4 分钟 → 重置；两次重置至少隔 5 分钟。
 */

const WD_FAILS = 3, WD_NOIP = 240, WD_GAP = 300;

function wd_step(st, o) {
	let ready = o.now - (st.last_reset ?? 0) >= WD_GAP;
	if (o.up) {
		st.down_since = null;
		st.fail = o.ping ? 0 : (st.fail ?? 0) + 1;
		if (st.fail >= WD_FAILS && ready) { st.fail = 0; st.last_reset = o.now; return 'ping'; }
		return null;
	}
	st.fail = 0;
	st.down_since ??= o.now;
	if (o.now - st.down_since >= WD_NOIP && ready) { st.down_since = null; st.last_reset = o.now; return 'noip'; }
	return null;
}

function wd_count(st, day) {
	st.resets = st.resets?.day == day ? { day, n: st.resets.n + 1 } : { day, n: 1 };
}

function wd_today(st, day) { return st?.resets?.day == day ? st.resets.n : 0; }

/* ---------- 指示灯 ---------- */

function parse_led_trigger(s) {
	let m = match(s ?? '', /\[([^\]]+)\]/);
	return m ? m[1] : 'none';
}

// on=false：记下现状、全部关掉；on=true：按记录恢复（只恢复还存在的灯）。返回 { save?, ops: [[名字, 触发器, 亮度]] }
function led_plan(on, cur, saved) {
	if (!on) {
		let ops = [];
		for (let n, v in cur) push(ops, [n, 'none', 0]);
		return { save: cur, ops };
	}
	let ops = [];
	for (let n, v in saved ?? {}) if (cur[n]) push(ops, [n, v.trigger, v.brightness]);
	return { ops };
}

function alert_push(list, a) {
	list = [a, ...(type(list) == 'array' ? list : [])];
	return length(list) > ALERT_MAX ? slice(list, 0, ALERT_MAX) : list;
}

// 告警推送地址：只接受 http(s)，不能有空白、引号和 shell 特殊字符（会作为参数传给 curl）
function webhook_ok(s) {
	if (type(s) != 'string' || length(s) > 300 || has_ctrl(s) || !match(s, /^https?:\/\/[^ ]+$/)) return false;
	for (let c in split('$`\'"\\<>|;{} ', '')) if (index(s, c) >= 0) return false;
	return true;
}

/* ---------- 我的规则、“全部代理”：写成 nikki 的 rule_provider / rule 段 ---------- */

// 域名或网址 → 小写域名；不合法返回 null
function norm_domain(s) {
	if (type(s) != 'string' || length(s) > 300) return null;
	let d = lc(trim(s));
	d = replace(d, /^[a-z][a-z0-9+.-]*:\/\//, '');
	d = split(d, /[\/?#]/)[0];
	d = replace(d, /:[0-9]{1,5}$/, '');
	d = rtrim(d, '.');
	if (length(d) < 3 || length(d) > 253) return null;
	if (!match(d, /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$/)) return null;
	return d;
}

// 分组名（规则的目标）：会写进逗号分隔的规则，挡住逗号、竖线、控制字符
function target_ok(s) {
	return type(s) == 'string' && length(s) >= 1 && length(s) <= 128 && !has_ctrl(s) && index(s, ',') < 0 && index(s, '|') < 0;
}

// FNV-1a 32 位：给分组名起一个只含安全字符、又稳定的规则集名字（路由器上不一定有 digest 模块）
function fnv32(s) {
	let h = 0x811c9dc5;
	for (let i = 0; i < length(s); i++) {
		h = (h ^ ord(s, i)) & 0xffffffff;
		h = (h * 0x01000193) & 0xffffffff;
	}
	return sprintf('%08x', h);
}

function provider_id(target) { return 'homectl_r_' + fnv32(target); }

const SRC_PROXY = 'homectl_src_proxy';

// rules: [{ domain, target }]；proxy_group: “全部代理”走的分组（null = 没用这个功能）；proxy_ips: 这些设备的 IP
function rules_plan(rules, proxy_group, proxy_ips) {
	let sets = [], by = {};
	if (proxy_group)
		push(sets, { name: SRC_PROXY, target: proxy_group, lines: map(proxy_ips ?? [], ip => 'SRC-IP-CIDR,' + ip + '/32') });
	for (let r in rules) {
		if (!by[r.target]) {
			by[r.target] = { name: provider_id(r.target), target: r.target, lines: [] };
			push(sets, by[r.target]);
		}
		push(by[r.target].lines, 'DOMAIN-SUFFIX,' + r.domain);
	}
	return { sets };
}

// 规则集的名字和目标决定 nikki 的配置；只有这个变了才要重启 nikki，内容变了热加载就行
function nikki_sig(sets) { return join(';', map(sets, s => s.name + '=' + s.target)); }

/* ---------- 定时任务、场景 ---------- */

function cron_ok(s) {
	if (type(s) != 'string' || length(s) > 100) return false;
	let f = split(trim(s), /\s+/);
	if (length(f) != 5) return false;
	for (let x in f) if (!match(x, /^[0-9*\/,-]+$/)) return false;
	return true;
}

function task_id_ok(s) { return type(s) == 'string' && match(s, /^[ts]_[0-9a-f]{12}$/) != null; }

function task_action_ok(a) {
	if (a == 'reboot' || a == 'backup' || a == 'sub_update') return true;
	if (type(a) != 'string') return false;
	if (match(a, /^wifi:(2g|5g|all):(on|off)$/)) return true;
	let m = match(a, /^scene:(.+)$/);
	return m != null && task_id_ok(m[1]);
}

function parse_step(s) {
	let m;
	if ((m = match(s, /^mode:(rule|global|direct)$/))) return { kind: 'mode', mode: m[1] };
	if ((m = match(s, /^wifi:(2g|5g|all):(on|off)$/))) return { kind: 'wifi', band: m[1], on: m[2] == 'on' };
	if ((m = match(s, /^block:(([0-9A-F]{2}:){5}[0-9A-F]{2}):(on|off)$/))) return { kind: 'block', mac: m[1], on: m[3] == 'on' };
	if ((m = match(s, /^select:([^|]+)\|(.+)$/)) && target_ok(m[1]) && target_ok(m[2])) return { kind: 'select', group: m[1], node: m[2] };
	return null;
}

/* ---------- 订阅 ---------- */

function sub_id_ok(s) { return type(s) == 'string' && match(s, /^[A-Za-z0-9_]{1,32}$/) != null; }

function sub_url_ok(s) {
	return type(s) == 'string' && length(s) <= 600 && match(s, /^https?:\/\/[][A-Za-z0-9.:_-]+\/[^ "'`\\]*$/) != null && !has_ctrl(s);
}

// 订阅地址等于凭据：给 App 看、写日志时只留主机名和最后 4 位
function mask_url(u) {
	let m = match(u ?? '', /^(https?:\/\/)([^\/@]*@)?([^\/]+)(.*)$/);
	return m ? m[1] + m[3] + '/…' + (length(m[4]) > 12 ? substr(m[4], -4) : '') : '…';
}

function scene_step_ok(s) { return type(s) == 'string' && length(s) <= 300 && !has_ctrl(s) && parse_step(s) != null; }

return {
	norm_domain, target_ok, fnv32, provider_id, SRC_PROXY, rules_plan, nikki_sig,
	cron_ok, task_id_ok, task_action_ok, parse_step, scene_step_ok, sub_id_ok, sub_url_ok, mask_url,
	VERSION, POLICIES, LOG_MAX, LOG_STATUS, HIST_MAX, ALERT_MAX,
	usage_add, days_in, month_daily, cycle_start, cycle_used, hist_push, hist_view, events_prune,
	alerts_eval, alert_push, webhook_ok,
	ip_like, parse_exit_ip, backup_id_ok, backup_name, wd_step, wd_count, wd_today, parse_led_trigger, led_plan,
	q, is_bool, one_of, has_ctrl, norm_mac, mac_section, utf8_len, note_ok, ipv4_ok, ifname_ok, clamp_int, kbps_ok,
	ip2int, int2ip, mask_bits, lan_net, parse_arp,
	nft_table, nft_rate, nft_ctl, parse_set_counters, pick_dscp,
	delta, rates, accumulate, day_key,
	log_entry_ok, log_push, txn_id_ok,
};
