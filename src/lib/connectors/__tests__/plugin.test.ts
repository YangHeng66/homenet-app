import { describe, expect, it } from 'vitest';
import { ConnectorError } from '../../errors';
import { createPlugin, type Ubus } from '../plugin';

type Route = (args: any) => unknown;

/** 假的 homectl：按方法名查表，返回值原样当作插件的回复；不在表里的方法当作 ubus“找不到” */
function fake(routes: Record<string, Route>) {
  const log: [string, any][] = [];
  const ubus: Ubus = async (object, method, args) => {
    log.push([`${object} ${method}`, args]);
    const fn = routes[method];
    if (object !== 'homectl' || !fn) throw new ConnectorError('device', `${object} ${method} 失败（找不到）`, 4);
    return fn(args ?? {}) as any;
  };
  return { ubus, log };
}

const ok = (data: unknown) => ({ ok: true, data });
const INFO = ok({ version: '0.1.0', features: ['client-note', 'client-limit', 'log'], limits: { 'client-policy': '没装 nikki' }, lan: { device: 'br-lan', ip: '192.168.1.1', cidr: '192.168.1.0/24' } });

describe('插件探测', () => {
  it('info 给出版本、功能和不可用的原因', async () => {
    const p = createPlugin(fake({ info: () => INFO }).ubus);
    expect(await p.info()).toEqual({ version: '0.1.0', features: ['client-note', 'client-limit', 'log'], limits: { 'client-policy': '没装 nikki' } });
    expect(await p.version()).toBe('0.1.0');
    expect(await p.features()).toEqual(['client-note', 'client-limit', 'log']);
  });

  it('路由器上没有 homectl 对象时报“没有安装插件”', async () => {
    const p = createPlugin(fake({}).ubus);
    await expect(p.info()).rejects.toMatchObject({ kind: 'unsupported', message: expect.stringContaining('没有安装 HomeNet 插件') });
  });

  it('ACL 拒绝时也当作没装（没有授权的账号看不到插件）', async () => {
    const ubus: Ubus = async () => { throw new ConnectorError('auth', '路由器拒绝了 homectl info'); };
    await expect(createPlugin(ubus).info()).rejects.toMatchObject({ kind: 'unsupported' });
  });

  it('网络错误照常往外抛，不误判成没装', async () => {
    const ubus: Ubus = async () => { throw new ConnectorError('timeout', '没有响应'); };
    await expect(createPlugin(ubus).info()).rejects.toMatchObject({ kind: 'timeout' });
  });
});

describe('插件的错误回复', () => {
  it('ok:false 转成 ConnectorError，unsupported 保留类型', async () => {
    const p = createPlugin(fake({
      client_set: a => (a.policy ? { ok: false, code: 'unsupported', err: '要 nikki' } : { ok: false, code: 'bad_arg', err: '参数不对：mac' }),
    }).ubus);
    await expect(p.setClientPolicy('AA:BB:CC:00:00:01', 'direct')).rejects.toMatchObject({ kind: 'unsupported', message: '要 nikki' });
    await expect(p.setClientNote('AA:BB:CC:00:00:01', '电视')).rejects.toMatchObject({ kind: 'device', message: '参数不对：mac' });
  });

  it('回复不成形时报设备错误', async () => {
    const p = createPlugin(fake({ clients: () => 'oops' }).ubus);
    await expect(p.clientControls()).rejects.toMatchObject({ kind: 'device' });
  });
});

describe('设备', () => {
  const LIST = ok({
    list: [
      { mac: 'AA:BB:CC:00:00:01', ip: '192.168.1.20', note: '客厅电视', policy: 'rule', limit_down: 10000, limit_up: 10000, blocked: false, rate: { down: 2000, up: 100 }, today: { down: 5000, up: 700 } },
      { mac: 'AA:BB:CC:00:00:02', ip: null, note: null, policy: 'direct', limit_down: 0, limit_up: 0, blocked: true, rate: { down: 0, up: 0 }, today: { down: 0, up: 0 } },
    ],
    txn: null,
  });

  it('clients 换算成 ClientControl：kbit/s → Mbps，今日用量上下行相加', async () => {
    const p = createPlugin(fake({ clients: () => LIST }).ubus);
    expect(await p.clientControls()).toEqual([
      { mac: 'AA:BB:CC:00:00:01', note: '客厅电视', policy: 'rule', limitMbps: 10, limitUpMbps: 10, blocked: false, rate: { down: 2000, up: 100 }, todayBytes: 5700, topDomains: [] },
      { mac: 'AA:BB:CC:00:00:02', note: undefined, policy: 'direct', limitMbps: 0, limitUpMbps: 0, blocked: true, rate: { down: 0, up: 0 }, todayBytes: 0, topDomains: [] },
    ]);
  });

  it('限速同时限上下行，Mbps → kbit/s 取整', async () => {
    const f = fake({ client_set: () => ok({}) });
    await createPlugin(f.ubus).setClientLimit('aa:bb:cc:00:00:01', 2.5);
    expect(f.log[0]).toEqual(['homectl client_set', { mac: 'AA:BB:CC:00:00:01', limit_down: 2500, limit_up: 2500 }]);
  });

  it('备注：空字符串或 null 表示清除', async () => {
    const f = fake({ client_set: () => ok({}) });
    const p = createPlugin(f.ubus);
    await p.setClientNote('AA:BB:CC:00:00:01', ' 书房 NAS ');
    await p.setClientNote('AA:BB:CC:00:00:01', null);
    expect(f.log.map(l => l[1].note)).toEqual(['书房 NAS', '']);
  });

  it('非法 MAC 不发请求', async () => {
    const f = fake({ client_set: () => ok({}) });
    await expect(createPlugin(f.ubus).setClientBlocked('xx', true)).rejects.toMatchObject({ kind: 'device' });
    expect(f.log).toEqual([]);
  });

  it('暂停别的设备不带事务', async () => {
    const f = fake({ client_set: () => ok({ client: {} }) });
    expect(await createPlugin(f.ubus).setClientBlocked('AA:BB:CC:00:00:01', true)).toBeUndefined();
    expect(f.log[0][1]).toEqual({ mac: 'AA:BB:CC:00:00:01', blocked: true });
  });

  it('暂停本机：路由器到点自己恢复，可以立即撤销', async () => {
    const f = fake({
      client_set: () => ok({ client: {}, txn: { id: '0123456789ab', secs: 300, deadline: 1 } }),
      txn_confirm: () => ok({}),
      txn_revert: () => ok({}),
    });
    const rb = await createPlugin(f.ubus).setClientBlocked('AA:BB:CC:00:00:01', true, { revertSecs: 300 });
    expect(f.log[0][1]).toEqual({ mac: 'AA:BB:CC:00:00:01', blocked: true, revert_secs: 300 });
    expect(rb).toMatchObject({ id: '0123456789ab', timeout: 300, revertBy: 'device', canRevertNow: true });
    await rb!.confirm();
    await rb!.revert();
    expect(f.log.slice(1)).toEqual([['homectl txn_confirm', { id: '0123456789ab' }], ['homectl txn_revert', { id: '0123456789ab' }]]);
  });
});

describe('日志', () => {
  it('秒 → 毫秒，写日志带上状态', async () => {
    const f = fake({
      log: () => ok([{ time: 1700000000, status: 'rb', action: '到点自动恢复上网', detail: 'AA:BB' }]),
      log_add: () => ok(true),
    });
    const p = createPlugin(f.ubus);
    expect(await p.log()).toEqual([{ time: 1700000000000, status: 'rb', action: '到点自动恢复上网', detail: 'AA:BB' }]);
    await p.addLog({ status: 'ok', action: '暂停 电视', detail: '手机' });
    expect(f.log[1]).toEqual(['homectl log_add', { status: 'ok', action: '暂停 电视', detail: '手机' }]);
  });
});

describe('没装插件', () => {
  it('调用任何功能都报“没有安装”', async () => {
    const p = createPlugin(fake({}).ubus);
    await expect(p.myRules()).rejects.toMatchObject({ kind: 'unsupported', message: expect.stringContaining('没有安装') });
  });
});

describe('流量日历和套餐', () => {
  it('usage：套餐 MB → 字节，带上本期已用', async () => {
    const p = createPlugin(fake({ usage: () => ok({ daily: [1, 2, 3], quota_mb: 102400, reset_day: 25, cycle_start: '2026-10-25', cycle_used: 99 }) }).ubus);
    expect(await p.usage()).toEqual({ daily: [1, 2, 3], quota: 102400 * 1048576, resetDay: 25, cycleStart: '2026-10-25', cycleUsed: 99, dayQuota: 0 });
  });

  it('setQuota：字节 → MB 取整', async () => {
    const f = fake({ usage_set: () => ok({}) });
    await createPlugin(f.ubus).setQuota(100 * 1024 ** 3, 1);
    expect(f.log[0][1]).toEqual({ quota_mb: 102400, reset_day: 1 });
  });
});

describe('历史和断线', () => {
  it('history：时间换成毫秒', async () => {
    const f = fake({ history: () => ok({ to: 1700000000, step: 60, down: [1, 2], up: [3, 4] }) });
    expect(await createPlugin(f.ubus).history('h')).toEqual({ to: 1700000000000, step: 60, down: [1, 2], up: [3, 4] });
    expect(f.log[0][1]).toEqual({ range: 'h' });
  });

  it('wanEvents：秒 → 毫秒', async () => {
    const p = createPlugin(fake({ wan_events: () => ok([1700000000, 1700000060]) }).ubus);
    expect(await p.wanEvents()).toEqual([1700000000000, 1700000060000]);
  });
});

describe('告警', () => {
  it('alerts 和 thresholds 换算字段名', async () => {
    const f = fake({
      alerts: () => ok([{ id: 'a1', time: 1700000000, level: 'bad', title: 'WAN 断开', detail: 'x', unread: true }]),
      thresholds: () => ok({ temp: 60, quota: 80, wan: 10, key_exit: true, webhook: '' }),
      thresholds_set: () => ok({}),
      alerts_read: () => ok(true),
    });
    const p = createPlugin(f.ubus);
    expect(await p.alerts()).toEqual([{ id: 'a1', time: 1700000000000, level: 'bad', title: 'WAN 断开', detail: 'x', unread: true }]);
    expect(await p.thresholds()).toEqual({ temp: 60, quota: 80, wan: 10, keyLineExit: true, webhook: '' });
    await p.setThresholds({ wan: 3, keyLineExit: false, webhook: 'https://ntfy.example/x' });
    expect(f.log.at(-1)![1]).toEqual({ wan: 3, key_exit: false, webhook: 'https://ntfy.example/x' });
    await p.markAlertsRead();
    expect(f.log.at(-1)![0]).toBe('homectl alerts_read');
  });
});

describe('每日限额', () => {
  it('usage 带上每日限额；setQuota 传 day_mb', async () => {
    const f = fake({
      usage: () => ok({ daily: [1], quota_mb: 1536000, reset_day: 1, day_mb: 51200, cycle_start: '2026-11-01', cycle_used: 1 }),
      usage_set: () => ok({}),
    });
    const p = createPlugin(f.ubus);
    expect((await p.usage()).dayQuota).toBe(51200 * 1048576);
    await p.setQuota(1500 * 1024 ** 3, 1, 50 * 1024 ** 3);
    expect(f.log.at(-1)![1]).toEqual({ quota_mb: 1536000, reset_day: 1, day_mb: 51200 });
  });
});

describe('备份', () => {
  it('列表时间换毫秒；分块读完拼成完整文件', async () => {
    const part = (s: string) => btoa(s);
    const f = fake({
      backups: () => ok([{ id: 'backup-r-20261121-0930.tar.gz', time: 1700000000, size: 6, auto: false }]),
      backup_read: a => ok(a.offset === 0 ? { size: 6, offset: 0, data: part('abc'), eof: false } : { size: 6, offset: 3, data: part('def'), eof: true }),
      backup_create: () => ok({ id: 'x' }),
    });
    const p = createPlugin(f.ubus);
    expect(await p.backups()).toEqual([{ id: 'backup-r-20261121-0930.tar.gz', name: 'backup-r-20261121-0930.tar.gz', time: 1700000000000, size: 6, auto: false }]);
    const bytes = await p.readBackup('backup-r-20261121-0930.tar.gz');
    expect(new TextDecoder().decode(bytes)).toBe('abcdef');
    expect(f.log.filter(l => l[0] === 'homectl backup_read').map(l => l[1].offset)).toEqual([0, 3]);
    await p.createBackup();
    expect(f.log.at(-1)![0]).toBe('homectl backup_create');
  });

  it('读到的长度对不上时报错，不保存半截文件', async () => {
    const p = createPlugin(fake({ backup_read: () => ok({ size: 10, offset: 0, data: btoa('abc'), eof: true }) }).ubus);
    await expect(p.readBackup('a.tar.gz')).rejects.toMatchObject({ kind: 'device' });
  });
});

describe('网口', () => {
  it('ports / setPort 换算字段名', async () => {
    const f = fake({
      ports: () => ok({ wan_watchdog: true, watchdog_resets_today: 2, eee_off: false, led: true, ssh_lan_only: true }),
      port_set: () => ok({}),
    });
    const p = createPlugin(f.ubus);
    expect(await p.ports()).toEqual({ wanWatchdog: true, watchdogResetsToday: 2, eeeOff: false, led: true, sshLanOnly: true });
    await p.setPort('eeeOff', true);
    expect(f.log.at(-1)![1]).toEqual({ key: 'eee_off', on: true });
  });
});

describe('经路由器核对出口', () => {
  it('启动后轮询到结果，解析出 IP', async () => {
    let polls = 0;
    const f = fake({
      exit_start: () => ok({ id: '0123456789ab' }),
      exit_result: () => ok(++polls < 2 ? { done: false } : { done: true, code: 200, body: 'ip=203.0.113.24\nloc=US\n' }),
    });
    const info = await createPlugin(f.ubus, { pollMs: 1 }).checkExit('https://example.com/cdn-cgi/trace');
    expect(info).toMatchObject({ ip: '203.0.113.24', region: 'US' });
  });

  it('核对地址返回非 2xx 时报错', async () => {
    const f = fake({ exit_start: () => ok({ id: '0123456789ab' }), exit_result: () => ok({ done: true, code: 502, body: '' }) });
    await expect(createPlugin(f.ubus, { pollMs: 1 }).checkExit('https://e.com/')).rejects.toMatchObject({ kind: 'device' });
  });

  it('一直没结果时超时', async () => {
    const f = fake({ exit_start: () => ok({ id: '0123456789ab' }), exit_result: () => ok({ done: false }) });
    await expect(createPlugin(f.ubus, { pollMs: 1, exitTimeoutMs: 20 }).checkExit('https://e.com/')).rejects.toMatchObject({ kind: 'timeout' });
  });

  it('setExitWatch：传给路由器每 10 分钟核对；null 表示不核对', async () => {
    const f = fake({ exit_set: () => ok({}) });
    const p = createPlugin(f.ubus);
    await p.setExitWatch('https://e.com/', '203.0.113.24');
    await p.setExitWatch(null);
    expect(f.log.map(l => l[1])).toEqual([{ url: 'https://e.com/', expect: '203.0.113.24' }, { url: '', expect: '' }]);
  });
});

describe('我的规则', () => {
  it('列表时间换毫秒；加规则返回要不要写进代理配置', async () => {
    const f = fake({
      rules: () => ok({ list: [{ domain: 'a.com', target: 'G1', added: 1700000000 }], backend: 'nikki', pending: true, sets: 1, proxy_group: 'Proxy' }),
      rule_add: () => ok({ domain: 'a.com', pending: false, errors: [] }),
      rule_del: () => ok({ domain: 'a.com', pending: false, errors: [] }),
      rules_apply: () => ok({}),
    });
    const p = createPlugin(f.ubus);
    expect(await p.myRules()).toEqual([{ domain: 'a.com', target: 'G1', addedAt: 1700000000000 }]);
    expect(await p.rulesState()).toEqual({ pending: true, proxyGroup: 'Proxy' });
    expect(await p.addMyRule('a.com', 'G1')).toEqual({ pending: false });
    await p.removeMyRule('a.com');
    await p.applyRules();
    expect(f.log.at(-1)).toEqual(['homectl rules_apply', { confirm: true }]);
  });

  it('热加载失败时报出来', async () => {
    const p = createPlugin(fake({ rule_add: () => ok({ domain: 'a.com', pending: false, errors: ['homectl_r_x：HTTP 500'] }) }).ubus);
    await expect(p.addMyRule('a.com', 'G1')).rejects.toMatchObject({ kind: 'device', message: expect.stringContaining('HTTP 500') });
  });

  it('全部代理带上分组', async () => {
    const f = fake({ client_set: () => ok({ client: {}, rules_pending: true }) });
    expect(await createPlugin(f.ubus).setClientPolicy('AA:BB:CC:00:00:01', 'proxy', 'Proxy')).toEqual({ pending: true });
    expect(f.log[0][1]).toEqual({ mac: 'AA:BB:CC:00:00:01', policy: 'proxy', proxy_group: 'Proxy' });
  });
});

describe('场景和定时任务', () => {
  it('scenes：步骤原样带回，说明由 App 生成', async () => {
    const p = createPlugin(fake({
      scenes: () => ok({ list: [{ id: 's_0123456789ab', name: '专注', desc: 'a\nb', icon: 'spark', hazard: false, steps: ['mode:global', 'wifi:2g:off'] }], active: 's_0123456789ab' }),
    }).ubus);
    const r = await p.scenes();
    expect(r.active).toBe('s_0123456789ab');
    expect(r.list[0]).toMatchObject({ id: 's_0123456789ab', name: '专注', actions: ['mode:global', 'wifi:2g:off'], hazard: false });
    expect(r.list[0].steps).toEqual([['i', '代理模式 → 全局'], ['w', '关闭2.4G Wi-Fi（连着的设备会断开）']]);
  });

  it('saveScene / deleteScene / applyScene', async () => {
    const f = fake({ scene_save: () => ok({ id: 's_0123456789ab' }), scene_del: () => ok([]), scene_apply: () => ok({}) });
    const p = createPlugin(f.ubus);
    expect(await p.saveScene({ name: '专注', desc: 'x', icon: 'spark', actions: ['mode:direct'] })).toBe('s_0123456789ab');
    expect(f.log[0][1]).toEqual({ name: '专注', desc: 'x', icon: 'spark', hazard: true, steps: ['mode:direct'] });
    await p.deleteScene('s_0123456789ab');
    await p.applyScene('s_0123456789ab');
    expect(f.log.map(l => l[0])).toEqual(['homectl scene_save', 'homectl scene_del', 'homectl scene_apply']);
  });

  it('tasks：算出下次运行时间；addTask / setTaskEnabled / removeTask', async () => {
    const f = fake({
      tasks: () => ok([{ id: 't_0123456789ab', name: '备份', schedule: '每天 03:00', cron: '0 3 * * *', icon: 'sync', action: 'backup', enabled: true }]),
      task_save: () => ok({ id: 't_0123456789ab', list: [] }),
      task_enable: () => ok([]),
      task_del: () => ok([]),
    });
    const p = createPlugin(f.ubus, { now: () => new Date('2026-11-21T04:00:00').getTime() });
    const [t] = await p.tasks();
    expect(t).toMatchObject({ id: 't_0123456789ab', action: 'backup', enabled: true, next: new Date('2026-11-22T03:00:00').getTime() });
    const added = await p.addTask({ name: '备份', schedule: '每天 03:00', cron: '0 3 * * *', icon: 'sync', action: 'backup', enabled: true });
    expect(added.id).toBe('t_0123456789ab');
    await p.setTaskEnabled('t_0123456789ab', false);
    await p.removeTask('t_0123456789ab');
    expect(f.log.slice(1).map(l => l[1])).toEqual([
      { name: '备份', schedule: '每天 03:00', cron: '0 3 * * *', icon: 'sync', action: 'backup', enabled: true },
      { id: 't_0123456789ab', on: false },
      { id: 't_0123456789ab' },
    ]);
  });
});

describe('订阅和远程通道', () => {
  const RAW = { list: [{ id: 'subscription', name: '家宽', url: 'https://s.example/…yaml', active: true, updated: 1797657595, used: '1 GB', total: '', expire: '' }], file: '', job: null };

  it('subs：秒换成毫秒，空的 file / job 不带', async () => {
    const p = createPlugin(fake({ subs: () => ok(RAW) }).ubus);
    expect(await p.subs()).toEqual({ list: [{ id: 'subscription', name: '家宽', maskedUrl: 'https://s.example/…yaml', active: true, updatedAt: 1797657595000, used: '1 GB', total: '', expire: '' }] });
  });

  it('useSub：只带填了的参数，去掉首尾空白，带 confirm', async () => {
    const f = fake({ sub_use: () => ok({ ...RAW, job: { running: true, stage: 'download' } }) });
    const st = await createPlugin(f.ubus).useSub({ name: ' 新的 ', url: ' https://s.example/a ' });
    expect(f.log[0]).toEqual(['homectl sub_use', { confirm: true, name: '新的', url: 'https://s.example/a' }]);
    expect(st.job).toEqual({ running: true, stage: 'download' });
  });

  it('回复不成形时报设备错误', async () => {
    await expect(createPlugin(fake({ subs: () => ok({}) }).ubus).subs()).rejects.toMatchObject({ kind: 'device' });
  });
});
