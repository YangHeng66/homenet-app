/*
 * 定时任务和场景的纯逻辑：cron 下次运行时间、按“时间 + 重复”生成 cron、场景步骤的编码和说明。
 * 步骤和动作的字符串格式和 router-plugin 的 core.uc（parse_step / task_action_ok）一致。
 */
import type { ImpactLine } from './types';

/* ───────── cron ───────── */

function field(s: string, lo: number, hi: number): Set<number> | null {
  const out = new Set<number>();
  for (const part of s.split(',')) {
    const m = /^(\*|(\d+)(?:-(\d+))?)(?:\/(\d+))?$/.exec(part);
    if (!m) return null;
    const step = m[4] ? +m[4] : 1;
    let a = lo, b = hi;
    if (m[2] != null) { a = +m[2]; b = m[3] != null ? +m[3] : m[4] ? hi : a; }
    if (a < lo || b > hi || a > b || step < 1) return null;
    for (let v = a; v <= b; v += step) out.add(v);
  }
  return out;
}

/** 下一次运行的时间（本地时区，毫秒）；表达式不对返回 undefined。最多往后找一年 */
export function cronNext(expr: string, from = Date.now()): number | undefined {
  const f = expr.trim().split(/\s+/);
  if (f.length !== 5) return undefined;
  const [mi, h, dom, mon, dow] = [field(f[0], 0, 59), field(f[1], 0, 23), field(f[2], 1, 31), field(f[3], 1, 12), field(f[4], 0, 7)];
  if (!mi || !h || !dom || !mon || !dow) return undefined;
  if (dow.has(7)) dow.add(0);
  const domAny = f[2] === '*', dowAny = f[4] === '*';
  const d = new Date(from);
  d.setSeconds(0, 0);
  d.setMinutes(d.getMinutes() + 1);
  for (let i = 0; i < 366 * 24 * 60; i++) {
    const dayOk = domAny && dowAny ? true : domAny ? dow.has(d.getDay()) : dowAny ? dom.has(d.getDate()) : dom.has(d.getDate()) || dow.has(d.getDay());
    if (!mon.has(d.getMonth() + 1) || !dayOk) { d.setDate(d.getDate() + 1); d.setHours(0, 0); continue; }
    if (!h.has(d.getHours())) { d.setHours(d.getHours() + 1, 0); continue; }
    if (mi.has(d.getMinutes())) return d.getTime();
    d.setMinutes(d.getMinutes() + 1);
  }
  return undefined;
}

export type Repeat = 'daily' | 'workday' | 'weekend' | 'sunday';
export const REPEATS: [Repeat, string][] = [['daily', '每天'], ['workday', '工作日'], ['weekend', '周末'], ['sunday', '每周日']];
const DOW: Record<Repeat, string> = { daily: '*', workday: '1-5', weekend: '0,6', sunday: '0' };

export function buildCron(hhmm: string, repeat: Repeat): { cron: string; schedule: string } | null {
  const m = /^(\d{1,2}):(\d{2})$/.exec(hhmm.trim());
  if (!m || +m[1] > 23 || +m[2] > 59) return null;
  const label = REPEATS.find(r => r[0] === repeat)![1];
  return { cron: `${+m[2]} ${+m[1]} * * ${DOW[repeat]}`, schedule: `${label} ${m[1].padStart(2, '0')}:${m[2]}` };
}

/* ───────── 场景步骤 ───────── */

export type Band = '2g' | '5g' | 'all';
export type Step =
  | { kind: 'mode'; mode: 'rule' | 'global' | 'direct' }
  | { kind: 'select'; group: string; node: string }
  | { kind: 'wifi'; band: Band; on: boolean }
  | { kind: 'block'; mac: string; on: boolean };

export function stepOf(s: Step): string {
  switch (s.kind) {
    case 'mode': return `mode:${s.mode}`;
    case 'select': return `select:${s.group}|${s.node}`;
    case 'wifi': return `wifi:${s.band}:${s.on ? 'on' : 'off'}`;
    case 'block': return `block:${s.mac}:${s.on ? 'on' : 'off'}`;
  }
}

export function parseStep(s: string): Step | null {
  let m: RegExpExecArray | null;
  if ((m = /^mode:(rule|global|direct)$/.exec(s))) return { kind: 'mode', mode: m[1] as 'rule' };
  if ((m = /^wifi:(2g|5g|all):(on|off)$/.exec(s))) return { kind: 'wifi', band: m[1] as Band, on: m[2] === 'on' };
  if ((m = /^block:((?:[0-9A-F]{2}:){5}[0-9A-F]{2}):(on|off)$/.exec(s))) return { kind: 'block', mac: m[1], on: m[2] === 'on' };
  if ((m = /^select:([^|,]+)\|([^,]+)$/.exec(s))) return { kind: 'select', group: m[1], node: m[2] };
  return null;
}

const BAND: Record<Band, string> = { '2g': '2.4G', '5g': '5G', all: '全部' };
const MODE: Record<string, string> = { rule: '规则', global: '全局', direct: '直连' };

export function describeStep(s: string, nameOf: (mac: string) => string | undefined = () => undefined): ImpactLine {
  const st = parseStep(s);
  if (!st) return ['w', `不认识的步骤：${s}`];
  switch (st.kind) {
    case 'mode': return st.mode === 'direct' ? ['x', '代理模式 → 直连（所有设备走本地出口）'] : ['i', `代理模式 → ${MODE[st.mode]}`];
    case 'select': return ['i', `${st.group} → ${st.node}`];
    case 'wifi': return st.on ? ['i', `打开${BAND[st.band]} Wi-Fi`] : ['w', `关闭${BAND[st.band]} Wi-Fi（连着的设备会断开）`];
    case 'block': return ['i', `${st.on ? '暂停' : '恢复'} ${nameOf(st.mac) ?? st.mac} 上网`];
  }
}

export function sceneImpact(steps: string[], nameOf?: (mac: string) => string | undefined): { lines: ImpactLine[]; hazard: boolean } {
  const lines = steps.map(x => describeStep(x, nameOf));
  return { lines, hazard: lines.some(l => l[0] === 'x') };
}

export function describeAction(a: string, scenes: { id: string; name: string }[]): string {
  if (a === 'reboot') return '重启路由器';
  if (a === 'backup') return '备份路由器配置';
  if (a === 'sub_update') return '更新全部订阅';
  let m: RegExpExecArray | null;
  if ((m = /^wifi:(2g|5g|all):(on|off)$/.exec(a))) return `${m[2] === 'on' ? '打开' : '关闭'}${BAND[m[1] as Band]} Wi-Fi`;
  if ((m = /^scene:(.+)$/.exec(a))) return `切到场景「${scenes.find(x => x.id === m![1])?.name ?? '已删除的场景'}」`;
  return a;
}
