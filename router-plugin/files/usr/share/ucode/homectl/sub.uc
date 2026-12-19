// nikki 订阅管理：查看、切换、换地址、更新。rpcd 插件只负责起后台任务，真正干活的是 /usr/libexec/homectl/sub-job。
// 顺序固定：下载 → 校验 → 备份旧配置 → 写入并重启 nikki → 经代理测通；测不通就写回旧配置再重启。
'use strict';

let fs = require('fs');
let core = require('homectl.core');
let sys = require('homectl.sys');
let act = require('homectl.act');

const SUB_DIR = '/etc/nikki/subscriptions';
const RUN_DIR = '/etc/nikki/run';
const STATE = sys.P.run + '/sub-state.json';
const JOB = sys.P.run + '/sub-job.json';
const BACKUP = sys.P.etc + '/sub-backup';
const JOB_MAX = 300;      // 后台任务超过这么久没结束就当它死了
const VERIFY_SECS = +(getenv('HOMECTL_VERIFY_SECS') ?? 75); // 集成测试里调短

function active_id(c) { return match(c.get('nikki', 'config', 'profile') ?? '', /^subscription:(.+)$/)?.[1] ?? null; }

function job_state() {
	let st = sys.read_json(STATE);
	if (st?.running && time() - st.started > JOB_MAX) st = { ...st, running: false, ok: false, err: '后台任务中断了' };
	return st;
}

function list() {
	let c = sys.cursor(), on = active_id(c), out = [];
	c.foreach('nikki', 'subscription', s => {
		if (!s.url) return;
		let st = fs.stat(SUB_DIR + '/' + s['.name'] + '.yaml');
		push(out, {
			id: s['.name'], name: s.name || s['.name'], url: core.mask_url(s.url), active: s['.name'] == on,
			updated: st?.mtime ?? 0, used: s.used ?? '', total: s.total ?? '', expire: s.expire ?? '',
		});
	});
	return out;
}

function view() {
	let p = sys.cursor().get('nikki', 'config', 'profile') ?? '';
	return { list: list(), file: match(p, /^file:(.+)$/)?.[1] ?? '', job: job_state() };
}

function set_state(st, patch) {
	for (let k, v in patch) st[k] = v;
	sys.write_json(STATE, st);
}

// req：{ id, name, url }。id 空 = 新增；url 空 = 用已存的地址
function start(req) {
	sys.ensure_dirs();
	if (job_state()?.running) return '上一次订阅操作还没结束';
	set_state({}, { running: true, stage: 'download', started: time() });
	if (!sys.write_json(JOB, req)) return '写任务文件失败';
	sys.spawn(sys.P.libexec + '/sub-job');
	return null;
}

/* ---------- 以下只在后台任务里跑，可以慢 ---------- */

// 先按平时的路由下载；失败再以 nobody 身份下载一次——nikki 默认让 nobody 绕过代理。
// 换过凭据、旧节点全失效时，走代理是拉不到新订阅的。
function download(url, ua, out) {
	let curl = ['-s', '-L', '-g', '-m', '40', '--connect-timeout', '10', '-A', ua, '-w', '%{stderr}%{http_code}', url];
	let code = out + '.code', last = 0;
	for (let pre in [['curl'], ['start-stop-daemon', '-S', '-u', 'nobody', '-c', 'nobody:nogroup', '-x', '/usr/bin/curl', '--']]) {
		sys.run_raw(join(' ', map([...pre, ...curl], core.q)) + ' >' + core.q(out) + ' 2>' + core.q(code));
		let n = +(match(fs.readfile(code) ?? '', /([0-9]{3})\s*$/)?.[1] ?? 0);
		if (n >= 200 && n < 300) return null;
		last = n || last;
	}
	return last ? '订阅地址返回 HTTP ' + last + (last == 404 ? '（地址失效了？）' : '') : '下载失败，路由器连不上这个地址';
}

function validate(dir) {
	let f = dir + '/config.yaml';
	if (sys.run(['yq', '-e', 'has("proxies") or has("proxy-providers")', f]).code != 0)
		return '不是 Clash / mihomo 格式的订阅（要 YAML，不能是 base64 节点链接）';
	for (let n in fs.lsdir(RUN_DIR) ?? []) if (match(lc(n), /\.(dat|mmdb|metadb)$/)) fs.symlink(RUN_DIR + '/' + n, dir + '/' + n);
	// 缺 geo 文件时 mihomo 会去下载、可能卡很久，最多等 60 秒
	let r = sys.run_raw('mihomo -d ' + core.q(dir) + ' -t >' + core.q(dir + '/test.log') + ' 2>&1 & p=$!; ( sleep 60; kill $p ) >/dev/null 2>&1 & w=$!; wait $p; rc=$?; kill $w 2>/dev/null; ( exit $rc )');
	if (r.code == 0) return null;
	let msg = match(fs.readfile(dir + '/test.log') ?? '', /level=error msg="([^"]+)"/)?.[1];
	return '配置校验不通过' + (msg ? '：' + substr(msg, 0, 120) : '');
}

// 切完以后真的能上网才算成功：测兜底规则（MATCH）指向的分组
function verify() {
	let until = time() + VERIFY_SECS, up = false;
	while (time() < until) {
		system('sleep 3');
		let r = act.mh('GET', '/rules'), rules = null;
		if (!act.mh_ok(r)) continue;
		up = true;
		try { rules = json(r.body)?.rules; } catch (e) { }
		let target = filter(rules ?? [], x => lc(x.type) == 'match')[0]?.proxy ?? 'GLOBAL';
		if (target == 'DIRECT') return null;
		if (act.mh_ok(act.mh('GET', '/proxies/' + act.urlenc(target) + '/delay?timeout=8000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204'))) return null;
	}
	return up ? '切过去以后节点都连不上' : 'nikki 没有正常启动';
}

function restart() { sys.run(['/etc/init.d/nikki', 'restart']); }

function run_job(st, req, dir) {
	let c = sys.cursor(), on = active_id(c), id = req.id || 'hn_' + sys.rand_id();
	let old = req.id ? c.get_all('nikki', id) : {};
	if (!old) return { err: '没有这个订阅' };
	let url = req.url || old.url, name = req.name || old.name || id, f = SUB_DIR + '/' + id + '.yaml';
	set_state(st, { name });
	let err = download(url, old.user_agent || 'clash', dir + '/config.yaml');
	if (err) return { err };
	set_state(st, { stage: 'check' });
	let body = fs.readfile(dir + '/config.yaml');
	let same = body == fs.readfile(f), in_use = id == on;
	if (!same && (err = validate(dir))) return { err };
	// 正在用的订阅内容没变：只存名字和地址，不重启
	let need = !(in_use && same);

	fs.mkdir(BACKUP, 0700);
	let cfg = fs.readfile('/etc/config/nikki'), prev = fs.readfile(f);
	fs.writefile(BACKUP + '/nikki', cfg);
	fs.chmod(BACKUP + '/nikki', 0600);

	c.set('nikki', id, 'subscription');
	for (let k, v in { name, url, user_agent: old.user_agent || 'clash', prefer: old.prefer || 'remote' }) c.set('nikki', id, k, v);
	c.set('nikki', 'config', 'profile', 'subscription:' + id);
	c.save('nikki');
	if (!c.commit('nikki')) return { err: '写 nikki 配置失败' };
	if (!need) return { changed: false };

	fs.mkdir(SUB_DIR, 0755);
	fs.writefile(f, body);
	set_state(st, { stage: 'restart' });
	restart();
	err = verify();
	if (!err) return { changed: true };

	set_state(st, { stage: 'rollback' });
	// nikki 启动时会往 uci 写没提交的订阅流量信息，先丢掉，免得混进恢复的配置
	sys.run(['uci', '-q', 'revert', 'nikki']);
	fs.writefile('/etc/config/nikki', cfg);
	if (prev != null) fs.writefile(f, prev); else fs.unlink(f);
	restart();
	return { err: err + '，已退回原来的订阅' };
}

// 同步执行，返回错误文本或 null。req 为 null 时更新正在用的订阅（定时任务）
function job(req) {
	sys.ensure_dirs();
	let auto = req == null;
	if (auto) {
		if (job_state()?.running) return '上一次订阅操作还没结束';
		let id = active_id(sys.cursor());
		if (!id) return 'nikki 现在没有用订阅';
		req = { id };
	}
	let st = { running: true, stage: 'download', started: time() }, r;
	set_state(st, {});
	let dir = trim(sys.run(['mktemp', '-d', '/tmp/homectl-sub.XXXXXX']).out);
	try { r = run_job(st, req, dir); } catch (e) { r = { err: '内部错误：' + e.message }; }
	if (match(dir, /^\/tmp\/homectl-sub\./)) sys.run(['rm', '-rf', dir]);
	set_state(st, { running: false, stage: 'done', ok: !r.err, err: r.err ?? '', changed: !!r.changed, at: time() });
	// 定时任务由 task_run 自己记
	if (!auto) sys.log_add({ status: r.err ? 'err' : 'ok', action: (req.url ? '更换' : '更新 / 切换') + '订阅「' + (st.name ?? '') + '」', detail: r.err ?? (r.changed ? '已重启代理' : '内容没变，没有重启') });
	return r.err ?? null;
}

function remove(id) {
	let c = sys.cursor();
	if (c.get('nikki', id) != 'subscription') return '没有这个订阅';
	if (active_id(c) == id) return '正在用的订阅不能删，先切到别的';
	c.delete('nikki', id);
	c.save('nikki');
	if (!c.commit('nikki')) return '写 nikki 配置失败';
	fs.unlink(SUB_DIR + '/' + id + '.yaml');
	return null;
}

return { active_id, view, start, job, remove, JOB };
