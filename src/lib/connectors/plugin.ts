/*
 * 路由器插件 homectl 的连接器：经路由器连接器的 ubus 调用（同一个 rpcd 会话），插件在 router-plugin/。
 * 插件统一回复 { ok: true, data } / { ok: false, code, err }。没装插件时 ubus 报“找不到”（或账号没被授权），
 * info() 抛 ConnectorError('unsupported')，界面据此显示安装说明。
 */
import { ConnectorError } from '../errors';
import { parseExit } from './mihomo';
import { cronNext, sceneImpact } from '../sched';
import type {
  AlertItem, AlertThresholds, BackupItem, ClientControl, ExitInfo, MyRule, PortSettings, Scene, ScheduledTask, SubJob, SubState, ClientPolicy, LogEntry, PluginConnector, PluginFeature, PluginInfo, Rollback, SpeedHistory, UsageMonth,
} from '../types';

export type Ubus = <T = any>(object: string, method: string, args?: Record<string, unknown>) => Promise<T>;

const OBJ = 'homectl';
/** ubus 状态码：3 没有这个方法，4 找不到对象 */
const UBUS_NOT_FOUND = [3, 4];
const NOT_INSTALLED = '路由器上没有安装 HomeNet 插件';
const MAC_RE = /^([0-9A-F]{2}:){5}[0-9A-F]{2}$/;

interface Reply<T> { ok: boolean; data?: T; code?: string; err?: string }
interface RawClient {
  mac: string; ip: string | null; note: string | null; policy: ClientPolicy;
  limit_down: number; limit_up: number; blocked: boolean;
  rate: { down: number; up: number }; today: { down: number; up: number };
}
interface RawTxn { id: string; secs: number; deadline: number }
interface RawSubs {
  list: { id: string; name: string; url: string; active: boolean; updated: number; used: string; total: string; expire: string }[];
  file: string; job: SubJob | null;
}
interface RawThresholds { temp: number; quota: number; wan: number; key_exit: boolean; webhook: string }
const MiB = 1048576;

function normMac(mac: string): string {
  const m = mac.trim().toUpperCase().replace(/-/g, ':');
  if (!MAC_RE.test(m)) throw new ConnectorError('device', '参数不合法：MAC 地址');
  return m;
}

const kbps = (mbps: number) => Math.max(0, Math.round(mbps * 1000));

export interface PluginOptions {
  /** 出口核对轮询间隔和总超时（测试用） */
  pollMs?: number;
  exitTimeoutMs?: number;
  now?: () => number;
}

const sleep = (ms: number) => new Promise(r => setTimeout(r, ms));

function b64bytes(s: string): Uint8Array {
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function createPlugin(ubus: Ubus, opts: PluginOptions = {}): PluginConnector {
  const pollMs = opts.pollMs ?? 700, exitTimeout = opts.exitTimeoutMs ?? 15_000, now = opts.now ?? Date.now;
  async function call<T>(method: string, args?: Record<string, unknown>): Promise<T> {
    let r: Reply<T>;
    try {
      r = await ubus<Reply<T>>(OBJ, method, args);
    } catch (e) {
      if (e instanceof ConnectorError && ((e.kind === 'device' && UBUS_NOT_FOUND.includes(e.status ?? -1)) || e.kind === 'auth'))
        throw new ConnectorError('unsupported', NOT_INSTALLED);
      throw e;
    }
    if (!r || typeof r !== 'object' || typeof r.ok !== 'boolean') throw new ConnectorError('device', `插件 ${method} 的回复不成形`);
    if (!r.ok) throw new ConnectorError(r.code === 'unsupported' ? 'unsupported' : 'device', r.err || `插件 ${method} 失败（${r.code}）`);
    return r.data as T;
  }

  /** 规则改动的回复：热加载失败要报出来，不然用户以为生效了 */
  function ruleResult(d: { pending: boolean; errors?: string[] }): { pending: boolean } {
    if (d.errors?.length) throw new ConnectorError('device', `规则已保存，但代理内核没重读成功：${d.errors.join('；')}`);
    return { pending: d.pending };
  }

  function txnRollback(t: RawTxn): Rollback {
    return {
      id: t.id,
      timeout: t.secs,
      revertBy: 'device',
      canRevertNow: true,
      async confirm() { await call('txn_confirm', { id: t.id }); },
      async revert() { await call('txn_revert', { id: t.id }); },
    };
  }

  function subState(d: RawSubs): SubState {
    if (!Array.isArray(d?.list)) throw new ConnectorError('device', '插件 subs 的回复不成形');
    return {
      list: d.list.map(x => ({ id: x.id, name: x.name, maskedUrl: x.url, active: x.active, updatedAt: x.updated * 1000, used: x.used, total: x.total, expire: x.expire })),
      ...(d.file ? { file: d.file } : {}),
      ...(d.job ? { job: d.job } : {}),
    };
  }

  const info = async (): Promise<PluginInfo> => {
    const d = await call<PluginInfo & { lan?: unknown }>('info');
    return { version: d.version, features: d.features ?? [], limits: d.limits ?? {} };
  };

  return {
    info,
    async version() { return (await info()).version; },
    async features(): Promise<PluginFeature[]> { return (await info()).features; },

    async clientControls(): Promise<ClientControl[]> {
      const d = await call<{ list: RawClient[] }>('clients');
      if (!Array.isArray(d?.list)) throw new ConnectorError('device', '插件 clients 的回复不成形');
      return d.list.map(c => ({
        mac: c.mac,
        note: c.note || undefined,
        policy: c.policy,
        limitMbps: c.limit_down / 1000,
        limitUpMbps: c.limit_up / 1000,
        blocked: c.blocked,
        rate: { down: c.rate?.down ?? 0, up: c.rate?.up ?? 0 },
        todayBytes: (c.today?.down ?? 0) + (c.today?.up ?? 0),
        topDomains: [],
      }));
    },
    async setClientNote(mac, note) { await call('client_set', { mac: normMac(mac), note: note?.trim() ?? '' }); },
    async setClientPolicy(mac, policy, proxyGroup) {
      const a: Record<string, unknown> = { mac: normMac(mac), policy };
      if (policy === 'proxy' && proxyGroup) a.proxy_group = proxyGroup;
      const d = await call<{ rules_pending?: boolean }>('client_set', a);
      return { pending: !!d?.rules_pending };
    },
    async setClientLimit(mac, mbps) { await call('client_set', { mac: normMac(mac), limit_down: kbps(mbps), limit_up: kbps(mbps) }); },
    async setClientBlocked(mac, blocked, opts) {
      const args: Record<string, unknown> = { mac: normMac(mac), blocked };
      if (blocked && opts?.revertSecs) args.revert_secs = Math.round(opts.revertSecs);
      const d = await call<{ txn?: RawTxn }>('client_set', args);
      return d?.txn ? txnRollback(d.txn) : undefined;
    },

    async log(): Promise<LogEntry[]> {
      const d = await call<{ time: number; status: LogEntry['status']; action: string; detail: string }[]>('log', { limit: 100 });
      return (d ?? []).map(e => ({ time: e.time * 1000, status: e.status, action: e.action, detail: e.detail }));
    },
    async addLog(e) { await call('log_add', { status: e.status, action: e.action, detail: e.detail }); },

    async myRules(): Promise<MyRule[]> {
      const d = await call<{ list: { domain: string; target: string; added: number }[] }>('rules');
      return (d?.list ?? []).map(r => ({ domain: r.domain, target: r.target, addedAt: r.added * 1000 }));
    },
    async addMyRule(domain, target) { return ruleResult(await call('rule_add', { domain, target })); },
    async removeMyRule(domain) { return ruleResult(await call('rule_del', { domain })); },
    async rulesState() {
      const d = await call<{ pending: boolean; proxy_group: string | null }>('rules');
      return { pending: d.pending, ...(d.proxy_group ? { proxyGroup: d.proxy_group } : {}) };
    },
    async applyRules() { await call('rules_apply', { confirm: true }); },
    async subs() { return subState(await call<RawSubs>('subs')); },
    async useSub(p) {
      const a: Record<string, unknown> = { confirm: true };
      for (const k of ['id', 'name', 'url'] as const) if (p[k]?.trim()) a[k] = p[k]!.trim();
      return subState(await call<RawSubs>('sub_use', a));
    },
    async removeSub(id) { return subState(await call<RawSubs>('sub_del', { id })); },
    async gateway() { return call('gateway'); },
    async alerts(): Promise<AlertItem[]> {
      const d = await call<(Omit<AlertItem, 'time'> & { time: number })[]>('alerts');
      return (d ?? []).map(a => ({ id: a.id, time: a.time * 1000, level: a.level, title: a.title, detail: a.detail, unread: a.unread }));
    },
    async markAlertsRead() { await call('alerts_read'); },
    async thresholds(): Promise<AlertThresholds> {
      const t = await call<RawThresholds>('thresholds');
      return { temp: t.temp, quota: t.quota, wan: t.wan, keyLineExit: t.key_exit, webhook: t.webhook };
    },
    async setThresholds(p) {
      const a: Record<string, unknown> = {};
      for (const k of ['temp', 'quota', 'wan'] as const) if (p[k] != null) a[k] = Math.round(p[k]!);
      if (p.keyLineExit != null) a.key_exit = p.keyLineExit;
      if (p.webhook != null) a.webhook = p.webhook.trim();
      await call('thresholds_set', a);
    },
    async tasks(): Promise<ScheduledTask[]> {
      const d = await call<Omit<ScheduledTask, 'next'>[]>('tasks');
      return (d ?? []).map(t => ({ ...t, next: t.enabled ? cronNext(t.cron, now()) : undefined }));
    },
    async setTaskEnabled(id, on) { await call('task_enable', { id, on }); },
    async addTask(t) {
      const d = await call<{ id: string }>('task_save', { name: t.name, schedule: t.schedule, cron: t.cron, icon: t.icon, action: t.action, enabled: t.enabled });
      return { ...t, id: d.id, next: t.enabled ? cronNext(t.cron, now()) : undefined };
    },
    async removeTask(id) { await call('task_del', { id }); },
    async usage(): Promise<UsageMonth> {
      const d = await call<{ daily: number[]; quota_mb: number; reset_day: number; day_mb?: number; cycle_start: string; cycle_used: number }>('usage');
      return { daily: d.daily, quota: d.quota_mb * MiB, resetDay: d.reset_day, cycleStart: d.cycle_start, cycleUsed: d.cycle_used, dayQuota: (d.day_mb ?? 0) * MiB };
    },
    async setQuota(quota, resetDay, dayQuota) {
      const a: Record<string, unknown> = { quota_mb: Math.round(quota / MiB), reset_day: resetDay };
      if (dayQuota != null) a.day_mb = Math.round(dayQuota / MiB);
      await call('usage_set', a);
    },
    async trafficTop(by) {
      if (by === 'domain') throw new ConnectorError('unsupported', '插件这个版本还没有按域名的流量排行');
      const d = await call<{ list: RawClient[] }>('clients');
      return (d?.list ?? [])
        .map(c => ({ name: c.note || c.mac, bytes: (c.today?.down ?? 0) + (c.today?.up ?? 0), via: c.policy === 'direct' ? '直连' : '规则' }))
        .filter(x => x.bytes > 0)
        .sort((a, b) => b.bytes - a.bytes);
    },
    async wanEvents() { return ((await call<number[]>('wan_events')) ?? []).map(t => t * 1000); },
    async history(range): Promise<SpeedHistory> {
      const d = await call<SpeedHistory>('history', { range });
      return { to: d.to * 1000, step: d.step, down: d.down, up: d.up };
    },
    async ports(): Promise<PortSettings> {
      const d = await call<{ wan_watchdog: boolean; watchdog_resets_today: number; eee_off: boolean; led: boolean; ssh_lan_only: boolean }>('ports');
      return { wanWatchdog: d.wan_watchdog, watchdogResetsToday: d.watchdog_resets_today, eeeOff: d.eee_off, led: d.led, sshLanOnly: d.ssh_lan_only };
    },
    async setPort(k, on) {
      const key = { wanWatchdog: 'wan_watchdog', eeeOff: 'eee_off', led: 'led', sshLanOnly: 'ssh_lan_only' }[k];
      await call('port_set', { key, on });
    },
    async backups(): Promise<BackupItem[]> {
      const d = await call<{ id: string; time: number; size: number; auto: boolean }[]>('backups');
      return (d ?? []).map(b => ({ id: b.id, name: b.id, time: b.time * 1000, size: b.size, auto: b.auto }));
    },
    async createBackup() { await call('backup_create'); },
    async readBackup(id) {
      const parts: Uint8Array[] = [];
      let offset = 0, size = 0;
      for (let guard = 0; guard < 2000; guard++) {
        const d = await call<{ size: number; offset: number; data: string; eof: boolean }>('backup_read', { id, offset });
        const b = b64bytes(d.data);
        parts.push(b);
        offset += b.length;
        size = d.size;
        if (d.eof || !b.length) break;
      }
      if (offset !== size) throw new ConnectorError('device', `备份没读完整（${offset} / ${size} 字节）`);
      const out = new Uint8Array(size);
      let p = 0;
      for (const b of parts) { out.set(b, p); p += b.length; }
      return out;
    },
    async restore(id) { await call('backup_restore', { id }); },

    async checkExit(url): Promise<ExitInfo> {
      const { id } = await call<{ id: string }>('exit_start', { url });
      const until = now() + exitTimeout;
      while (now() < until) {
        await sleep(pollMs);
        const r = await call<{ done: boolean; code?: number; body?: string }>('exit_result', { id });
        if (!r.done) continue;
        if (!r.code || r.code < 200 || r.code >= 300) throw new ConnectorError('device', r.code ? `核对地址返回 HTTP ${r.code}` : '路由器经代理连不上核对地址');
        return { ...parseExit(r.body ?? ''), checkedAt: now() };
      }
      throw new ConnectorError('timeout', '路由器核对出口超时');
    },
    async setExitWatch(url, expect) { await call('exit_set', { url: url ?? '', expect: url ? expect ?? '' : '' }); },
    async scenes() {
      const d = await call<{ list: { id: string; name: string; desc: string; icon: Scene['icon']; hazard: boolean; steps: string[] }[]; active: string }>('scenes');
      const list: Scene[] = (d?.list ?? []).map(x => {
        const im = sceneImpact(x.steps);
        return { id: x.id, name: x.name, desc: x.desc, icon: x.icon, hazard: x.hazard || im.hazard, steps: im.lines, actions: x.steps };
      });
      return { list, active: d?.active ?? '' };
    },
    async applyScene(id) { await call('scene_apply', { id }); },
    async saveScene(sc) {
      const a: Record<string, unknown> = { name: sc.name, desc: sc.desc, icon: sc.icon, hazard: sceneImpact(sc.actions).hazard, steps: sc.actions };
      if (sc.id) a.id = sc.id;
      return (await call<{ id: string }>('scene_save', { ...(sc.id ? { id: sc.id } : {}), ...a })).id;
    },
    async deleteScene(id) { await call('scene_del', { id }); },
  };
}
