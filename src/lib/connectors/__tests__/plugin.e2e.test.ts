/*
 * 端到端：App 的真实连接器（HTTP → uhttpd /ubus → rpcd → homectl 插件 → uci / nft）。
 * 只在 npm run test:router 起好容器、设置了 HOMENET_E2E_URL 时运行，平时跳过。
 */
import { describe, expect, it } from 'vitest';
import { createConnectors, createPlugin } from '..';
import type { Profile } from '../../types';

const URL_ = process.env.HOMENET_E2E_URL;
const profile: Profile = { id: 'e2e', name: 'e2e', demo: false, keyLines: [], router: { url: URL_ ?? 'http://127.0.0.1', username: 'root', secret: 'homenet-e2e' } };

describe.skipIf(!URL_)('路由器插件端到端', () => {
  const c = createConnectors(profile, { allowPublic: true });
  const p = c.plugin!;
  const MAC = 'AA:BB:CC:00:00:20';

  it('探测到插件和可用功能', async () => {
    const info = await p.info();
    expect(info.version).toMatch(/^\d+\.\d+\.\d+$/);
    expect(info.features).toEqual(expect.arrayContaining(['client-note', 'client-block', 'client-limit', 'client-stats', 'client-policy', 'log']));
    expect(info.features).toEqual(expect.arrayContaining(['my-rules', 'scenes', 'tasks', 'backup', 'usage']));
    expect(info.limits['policy-proxy']).toBeUndefined();
  });

  it('路由器上没有这个 ubus 对象时认成“没装”（真 rpcd 的 ACL 拒绝）', async () => {
    const missing = createPlugin((_o, m, a) => c.router!.ubus('homectl_not_installed', m, a));
    await expect(missing.info()).rejects.toMatchObject({ kind: 'unsupported' });
  });

  it('中文备注写进去再读出来', async () => {
    await p.setClientNote(MAC, '客厅电视');
    const ctl = (await p.clientControls()).find(x => x.mac === MAC);
    expect(ctl?.note).toBe('客厅电视');
    await expect(p.setClientNote(MAC, 'a"b')).rejects.toMatchObject({ kind: 'device' });
  });

  it('限速、直连、暂停都能设置和取消', async () => {
    await p.setClientLimit(MAC, 10);
    await p.setClientPolicy(MAC, 'direct');
    await p.setClientBlocked(MAC, true);
    let ctl = (await p.clientControls()).find(x => x.mac === MAC)!;
    expect(ctl).toMatchObject({ limitMbps: 10, limitUpMbps: 10, policy: 'direct', blocked: true });
    await expect(p.setClientPolicy(MAC, 'proxy')).rejects.toMatchObject({ kind: 'device', message: expect.stringContaining('proxy_group') });
    await p.setClientLimit(MAC, 0);
    await p.setClientPolicy(MAC, 'rule');
    await p.setClientBlocked(MAC, false);
    ctl = (await p.clientControls()).find(x => x.mac === MAC)!;
    expect(ctl).toMatchObject({ limitMbps: 0, policy: 'rule', blocked: false });
  });

  it('暂停本机返回由路由器恢复的事务，撤销后恢复上网', async () => {
    const rb = await p.setClientBlocked(MAC, true, { revertSecs: 60 });
    expect(rb).toMatchObject({ timeout: 60, revertBy: 'device', canRevertNow: true });
    await rb!.revert();
    expect((await p.clientControls()).find(x => x.mac === MAC)?.blocked).toBe(false);
  });

  it('操作记录', async () => {
    await p.addLog({ status: 'ok', action: '端到端测试', detail: 'vitest' });
    expect((await p.log())[0]).toMatchObject({ status: 'ok', action: '端到端测试' });
  });

  it('流量日历、套餐、历史、告警门限', async () => {
    await p.setQuota(100 * 1024 ** 3, 25);
    const u = await p.usage();
    expect(u).toMatchObject({ quota: 100 * 1024 ** 3, resetDay: 25 });
    expect(u.daily.length).toBe(new Date().getDate());
    const h = await p.history('d');
    expect([h.down.length, h.step]).toEqual([48, 1800]);
    await p.setThresholds({ quota: 90, webhook: 'https://ntfy.example/homenet' });
    expect(await p.thresholds()).toMatchObject({ quota: 90, webhook: 'https://ntfy.example/homenet' });
    await expect(p.setThresholds({ webhook: 'https://x/$(id)' })).rejects.toMatchObject({ kind: 'device' });
    expect(Array.isArray(await p.alerts())).toBe(true);
    expect(Array.isArray(await p.wanEvents())).toBe(true);
  });

  it('备份：生成、列出、整份读回来（gzip）', async () => {
    await p.createBackup();
    const list = await p.backups();
    expect(list[0].id).toMatch(/^backup-.*\.tar\.gz$/);
    const bytes = await p.readBackup(list[0].id);
    expect(bytes.length).toBe(list[0].size);
    expect([bytes[0], bytes[1]]).toEqual([0x1f, 0x8b]);
  });

  it('网口：SSH 只允许内网能开能关，没有 ethtool 时 EEE 报不支持', async () => {
    await p.setPort('sshLanOnly', true);
    expect((await p.ports()).sshLanOnly).toBe(true);
    await p.setPort('sshLanOnly', false);
    expect((await p.ports()).sshLanOnly).toBe(false);
    await expect(p.setPort('eeeOff', true)).rejects.toMatchObject({ kind: 'unsupported' });
  });

  it('经路由器核对出口', async () => {
    expect(await p.checkExit('https://example.com/cdn-cgi/trace')).toMatchObject({ ip: '203.0.113.24', region: 'US' });
    await p.setExitWatch('https://example.com/cdn-cgi/trace', '203.0.113.24');
    await p.setExitWatch(null);
  });

  it('每日限额', async () => {
    await p.setQuota(1500 * 1024 ** 3, 1, 50 * 1024 ** 3);
    expect(await p.usage()).toMatchObject({ quota: 1500 * 1024 ** 3, dayQuota: 50 * 1024 ** 3 });
  });

  it('我的规则：第一次要写进代理配置，写进去之后同一分组热加载', async () => {
    expect(await p.addMyRule('example.com', '🎨 G1')).toEqual({ pending: true });
    expect((await p.rulesState()).pending).toBe(true);
    await p.applyRules();
    expect((await p.rulesState()).pending).toBe(false);
    expect(await p.addMyRule('other.com', '🎨 G1')).toEqual({ pending: false });
    expect((await p.myRules()).map(r => r.domain).sort()).toEqual(['example.com', 'other.com']);
    await p.removeMyRule('other.com');
  });

  it('全部代理：带上分组，规则集要写进配置', async () => {
    expect(await p.setClientPolicy(MAC, 'proxy', 'Proxy')).toEqual({ pending: true });
    expect((await p.rulesState()).proxyGroup).toBe('Proxy');
    await p.setClientPolicy(MAC, 'rule');
  });

  it('场景：保存、执行、删除', async () => {
    const id = await p.saveScene({ name: '专注', desc: '全局', icon: 'spark', actions: ['mode:global', 'wifi:2g:off'] });
    const { list } = await p.scenes();
    expect(list.find(x => x.id === id)).toMatchObject({ name: '专注', actions: ['mode:global', 'wifi:2g:off'] });
    await p.applyScene(id);
    expect((await p.scenes()).active).toBe(id);
    await expect(p.saveScene({ name: 'x', desc: '', icon: 'spark', actions: ['exec:reboot'] })).rejects.toMatchObject({ kind: 'device' });
    await p.deleteScene(id);
  });

  it('定时任务：新建、停用、删除，带下次运行时间', async () => {
    const t = await p.addTask({ name: '每天备份', schedule: '每天 03:00', cron: '0 3 * * *', icon: 'sync', action: 'backup', enabled: true });
    expect((await p.tasks()).find(x => x.id === t.id)?.next).toBeGreaterThan(Date.now());
    await p.setTaskEnabled(t.id, false);
    expect((await p.tasks()).find(x => x.id === t.id)?.enabled).toBe(false);
    await p.removeTask(t.id);
    expect((await p.tasks()).some(x => x.id === t.id)).toBe(false);
  });

  it('清掉备注', async () => {
    await p.setClientNote(MAC, null);
    expect((await p.clientControls()).find(x => x.mac === MAC)?.note).toBeUndefined();
  });
});
