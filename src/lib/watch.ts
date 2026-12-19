/*
 * 定期检查的判定规则：设备掉线、F50 温度过高、重点线路出口不对。
 *
 * 前台（App 打开时，用 store 里已有的数据）和后台（原生 JobScheduler 任务，见
 * android/.../WatchRules.java）用同一套规则；改这里要同步改 Java，两边的单测用例保持一致。
 *
 * - 只在状态变化时提醒（prev 是上次处于异常的项），恢复时发一条恢复提醒。
 * - 全部设备都连不上时多半是手机不在家，不算掉线，也不改变之前的状态。
 * - 温度降到门限以下 3° 才算恢复，避免在门限附近来回提醒。
 */
import type { Profile } from './types';
import type { ErrorView, ModuleKey } from './session';
import { ufiAuth } from './connectors/ufi';

export type WatchMod = ModuleKey;
export type WatchKey = WatchMod | 'temp' | 'exit';

export interface WatchRules {
  offline: boolean;
  /** null 表示不检查温度 */
  tempAbove: number | null;
  /** 没填时不检查出口 */
  exitExpect?: string;
  lineName?: string;
}

export interface Observation {
  online: Partial<Record<WatchMod, boolean>>;
  temp?: number;
  exitIp?: string;
}

export interface WatchAlert {
  key: WatchKey;
  /** true：出现异常；false：恢复 */
  on: boolean;
  title: string;
  body: string;
}

const MODS: WatchMod[] = ['router', 'mihomo', 'ufi'];
const NAME: Record<WatchMod, string> = { router: '路由器', mihomo: '代理内核', ufi: 'F50' };
const DOWN_HINT: Record<WatchMod, string> = {
  router: '别的设备正常，路由器的管理接口没有响应',
  mihomo: '路由器正常，代理的控制接口没有响应，nikki 可能停了',
  ufi: '别的设备正常，UFI-TOOLS 没有响应，F50 可能掉电或重启了',
};
const TEMP_HYST = 3;
const label = (m: WatchMod) => NAME[m] + (/[A-Za-z0-9]$/.test(NAME[m]) ? ' ' : '');

export function evaluate(obs: Observation, rules: WatchRules, prev: WatchKey[]): { active: WatchKey[]; alerts: WatchAlert[] } {
  const was = new Set(prev);
  const now = new Set(prev);

  const seen = MODS.filter(m => obs.online[m] !== undefined);
  const anyUp = seen.some(m => obs.online[m]);
  for (const m of MODS) {
    if (!rules.offline) { now.delete(m); continue; }
    if (obs.online[m] === undefined || !anyUp) continue;
    if (obs.online[m]) now.delete(m); else now.add(m);
  }

  if (rules.tempAbove == null) now.delete('temp');
  else if (obs.temp !== undefined) {
    if (obs.temp >= rules.tempAbove) now.add('temp');
    else if (obs.temp <= rules.tempAbove - TEMP_HYST) now.delete('temp');
  }

  if (!rules.exitExpect) now.delete('exit');
  else if (obs.exitIp) {
    if (obs.exitIp === rules.exitExpect) now.delete('exit'); else now.add('exit');
  }

  const line = rules.lineName || '重点线路';
  const alerts: WatchAlert[] = [];
  const order: WatchKey[] = [...MODS, 'temp', 'exit'];
  for (const k of order) {
    const on = now.has(k);
    if (on === was.has(k)) continue;
    if (k === 'temp') {
      alerts.push(on
        ? { key: k, on, title: `F50 温度 ${obs.temp}°`, body: `超过提醒门限 ${rules.tempAbove}°，F50 到一定温度会自己限速` }
        : { key: k, on, title: 'F50 温度降下来了', body: `现在 ${obs.temp}°` });
    } else if (k === 'exit') {
      alerts.push(on
        ? { key: k, on, title: `${line} 出口不对`, body: `现在是 ${obs.exitIp}，应为 ${rules.exitExpect}` }
        : { key: k, on, title: `${line} 出口恢复正常`, body: `出口 ${obs.exitIp}` });
    } else {
      alerts.push(on
        ? { key: k, on, title: `${label(k)}连不上`, body: DOWN_HINT[k] }
        : { key: k, on, title: `${label(k)}恢复了`, body: '又能连上了' });
    }
  }
  return { active: order.filter(k => now.has(k)), alerts };
}

/** 各模块最近一次请求的结果 → 在线 / 离线。连不上、超时算离线；密码不对等说明设备在线 */
export function observeHealth(health: Partial<Record<WatchMod, ErrorView | 'ok'>>, mods: WatchMod[]): Partial<Record<WatchMod, boolean>> {
  const out: Partial<Record<WatchMod, boolean>> = {};
  for (const m of mods) {
    const h = health[m];
    if (!h) continue;
    out[m] = h === 'ok' || (h.kind !== 'network' && h.kind !== 'timeout');
  }
  return out;
}

/** 交给原生后台任务的配置。只带地址和 UFI 口令的哈希（UFI-TOOLS 鉴权头本来就是它），不带路由器密码和 mihomo secret */
export interface WatchConfig {
  profile: string;
  rules: { offline: boolean; tempAbove: number | null };
  /** 能打开就算在线（LuCI 首页） */
  router?: string;
  /** 有 HTTP 响应就算在线（401 也算） */
  mihomo?: string;
  ufi?: { url: string; token: string };
  exit?: { url: string; expect: string; name: string };
}

const trim = (u: string) => u.replace(/\/+$/, '');

export function buildWatchConfig(p: Profile, rules: WatchRules): WatchConfig {
  const c: WatchConfig = { profile: p.name, rules: { offline: rules.offline, tempAbove: rules.tempAbove } };
  if (p.router) c.router = trim(p.router.url);
  if (p.mihomo) c.mihomo = `${trim(p.mihomo.url)}/version`;
  if (p.ufi) c.ufi = { url: trim(p.ufi.url), token: p.ufi.secret ? ufiAuth(p.ufi.secret) : '' };
  const k = p.keyLines[0];
  if (rules.exitExpect && k?.checkUrl && k.expectIp) c.exit = { url: k.checkUrl, expect: k.expectIp, name: k.name };
  return c;
}
