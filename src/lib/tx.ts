/*
 * 回滚事务：同一时间只有一个待确认的改动。
 *
 * - 剩余时间一律按截止时间算：App 在后台时定时器可能被冻结，回到前台 tick() 一次就能补上。
 * - 到点谁来恢复看 Rollback.revertBy：'device'（路由器 uci apply rollback）由设备自己恢复，
 *   App 不调 revert，只刷新和提示；'app'（F50）由 App 调 revert 写回旧值，失败就如实报告。
 * - 给了 probe 时，从 autoConfirmAfter（缺省 10）秒起每 3 秒检测一次，连续两次通过就自动确认，
 *   避免切换还没真正开始时读到旧状态就误判为“网络正常”。
 * - 开始时把事务写进日志（localStorage）。App 被杀后重启，recover() 按日志接着处理。
 */
import type { BandLock, Rat, Rollback } from './types';

export type RestoreSpec =
  | { op: 'ufi.lockBands'; arg: BandLock }
  | { op: 'ufi.setRat'; arg: Rat }
  | { op: 'ufi.setData'; arg: boolean };

export interface TxSpec {
  title: string;
  sub: string;
  rollback: Rollback;
  /** 显示“保留”按钮 */
  keep?: boolean;
  /** 网络检测，通过（连续两次）就自动确认 */
  probe?: () => Promise<boolean>;
  /** App 被杀后重启时用来写回旧值 */
  restore?: RestoreSpec;
  messages?: { keep?: string; revert?: string };
  onKeep?: () => unknown;
  onRevert?: () => unknown;
}

export type TxPhase = 'pending' | 'ok' | 'rb' | 'fail';

export interface TxView {
  id: string;
  title: string;
  sub: string;
  secs: number;
  left: number;
  phase: TxPhase;
  canKeep: boolean;
  canRevert: boolean;
  /** 正在检测网络 */
  checking: boolean;
  /** 不能立即撤销等情况给用户的说明 */
  note?: string;
}

export interface TxJournal {
  id: string;
  title: string;
  revertBy: 'device' | 'app';
  deadline: number;
  profileId: string;
  restore?: RestoreSpec;
}

export interface TxNotifier {
  pending(v: TxView, deadline: number): void;
  clear(): void;
  result(title: string, body: string): void;
}

interface KV {
  getItem(k: string): string | null;
  setItem(k: string, v: string): void;
  removeItem(k: string): void;
}

export interface TxEnv {
  kv: KV;
  notifier: TxNotifier;
  onChange(v: TxView | null): void;
  profileId(): string;
}

export const ROUTER_NOTE = '路由器不允许立即撤销（LuCI 默认权限里没有 uci rollback），到点会自动恢复';
const RESTART_NOTE = 'App 重启过，路由器只认原来的登录会话，没法再确认；到点会自动恢复';
const JOURNAL_KEY = 'homenet.tx';
const PROBE_AFTER = 10;
const PROBE_EVERY = 3000;
const PROBE_PASSES = 2;
const RECOVER_SECS = 30;
const SHOW_RESULT_MS = 2600;

const errText = (e: unknown) => (e instanceof Error ? e.message : String(e));

interface Current {
  spec: TxSpec;
  revertBy: 'device' | 'app';
  deadline: number;
  view: TxView;
  timer: ReturnType<typeof setInterval>;
  probeFrom: number;
  lastProbe: number;
  passes: number;
  probing: boolean;
  settling: boolean;
  journal: boolean;
}

export function createTx(env: TxEnv) {
  let cur: Current | null = null;
  let hideTimer: ReturnType<typeof setTimeout> | undefined;
  let shown: TxView | null = null;

  const emit = () => env.onChange(shown ? { ...shown } : null);

  function writeJournal(c: Current) {
    const j: TxJournal = { id: c.view.id, title: c.view.title, revertBy: c.revertBy, deadline: c.deadline, profileId: env.profileId() };
    if (c.spec.restore) j.restore = c.spec.restore;
    env.kv.setItem(JOURNAL_KEY, JSON.stringify(j));
  }

  function begin(spec: TxSpec, deadline: number, extra: Partial<TxView> = {}, journal = true): boolean {
    if (cur) return false;
    clearTimeout(hideTimer);
    const rb = spec.rollback;
    const revertBy = rb.revertBy ?? 'app';
    const canRevert = rb.canRevertNow ?? true;
    const secs = Math.max(1, Math.round((deadline - Date.now()) / 1000));
    const view: TxView = {
      id: rb.id, title: spec.title, sub: spec.sub, secs, left: secs, phase: 'pending',
      canKeep: !!spec.keep, canRevert, checking: false,
      ...(canRevert ? {} : { note: ROUTER_NOTE }),
      ...extra,
    };
    const c: Current = {
      spec, revertBy, deadline, view,
      timer: setInterval(tick, 1000),
      probeFrom: Date.now() + (rb.autoConfirmAfter ?? PROBE_AFTER) * 1000,
      lastProbe: -Infinity, passes: 0, probing: false, settling: false, journal,
    };
    cur = c;
    shown = view;
    if (journal) writeJournal(c);
    env.notifier.pending({ ...view }, deadline);
    emit();
    return true;
  }

  function finish(c: Current, phase: Exclude<TxPhase, 'pending'>, title: string, sub: string, keepJournal = false) {
    clearInterval(c.timer);
    if (cur === c) cur = null;
    if (c.journal && !keepJournal) env.kv.removeItem(JOURNAL_KEY);
    shown = { ...c.view, phase, title, sub, checking: false, left: 0 };
    env.notifier.clear();
    env.notifier.result(title, sub);
    emit();
    hideTimer = setTimeout(() => { shown = null; emit(); }, SHOW_RESULT_MS);
  }

  /** 不带倒计时的一条结果（重启后补报） */
  function notice(phase: Exclude<TxPhase, 'pending'>, title: string, sub: string) {
    clearTimeout(hideTimer);
    shown = { id: 'notice', title, sub, secs: 1, left: 0, phase, canKeep: false, canRevert: false, checking: false };
    env.notifier.result(title, sub);
    emit();
    hideTimer = setTimeout(() => { shown = null; emit(); }, SHOW_RESULT_MS * 2);
  }

  async function runProbe(c: Current) {
    c.probing = true;
    c.lastProbe = Date.now();
    if (!c.view.checking) { c.view.checking = true; env.notifier.pending({ ...c.view }, c.deadline); emit(); }
    let ok = false;
    try { ok = await c.spec.probe!(); } catch { ok = false; }
    c.probing = false;
    if (cur !== c || c.settling) return;
    c.passes = ok ? c.passes + 1 : 0;
    if (c.passes >= PROBE_PASSES) await doKeep(c, '网络正常，已自动保留');
  }

  async function onTimeout(c: Current) {
    c.settling = true;
    if (c.revertBy === 'device') {
      await Promise.resolve(c.spec.onRevert?.()).catch(() => {});
      finish(c, 'rb', c.spec.messages?.revert ?? '超时未确认，路由器已自动恢复', '已恢复原来的设置');
      return;
    }
    await doRevert(c, c.spec.messages?.revert ?? '超时未确认，已自动恢复');
  }

  function tick() {
    const c = cur;
    if (!c || c.settling) return;
    const now = Date.now();
    c.view.left = Math.max(0, Math.ceil((c.deadline - now) / 1000));
    if (c.view.left <= 0) { onTimeout(c); return; }
    if (c.spec.probe && !c.probing && now >= c.probeFrom && now - c.lastProbe >= PROBE_EVERY) runProbe(c);
    emit();
  }

  async function doKeep(c: Current, msg: string) {
    c.settling = true;
    try {
      await c.spec.rollback.confirm();
    } catch (e) {
      const sub = c.revertBy === 'device' ? `${errText(e)}；路由器会在倒计时结束后自动恢复` : errText(e);
      finish(c, 'fail', '确认失败', sub);
      return;
    }
    await Promise.resolve(c.spec.onKeep?.()).catch(() => {});
    finish(c, 'ok', msg, '已写入配置');
  }

  async function doRevert(c: Current, msg: string) {
    c.settling = true;
    try {
      await c.spec.rollback.revert();
    } catch (e) {
      finish(c, 'fail', '恢复失败', `${errText(e)}，请到设备上检查`, true);
      return;
    }
    await Promise.resolve(c.spec.onRevert?.()).catch(() => {});
    finish(c, 'rb', msg, '已恢复原来的设置');
  }

  return {
    start(spec: TxSpec): boolean {
      return begin(spec, Date.now() + spec.rollback.timeout * 1000);
    },
    busy: () => !!cur,
    view: () => shown,
    /** 回到前台时补一拍 */
    tick,
    async keep(msg = '已保留') {
      const c = cur;
      if (!c || c.settling || !c.view.canKeep) return;
      await doKeep(c, c.spec.messages?.keep ?? msg);
    },
    async revert(msg = '已恢复') {
      const c = cur;
      if (!c || c.settling || !c.view.canRevert) return;
      await doRevert(c, c.spec.messages?.revert ?? msg);
    },
    /**
     * 启动时调用：上次 App 被杀时还有没确认的改动，就接着处理。返回是否处理了。
     * run 按日志里的 restore 写回旧值（F50 的改动）。
     */
    recover(run: (r: RestoreSpec) => Promise<void>, onRevert?: () => unknown): boolean {
      const raw = env.kv.getItem(JOURNAL_KEY);
      if (!raw || cur) return false;
      let j: TxJournal;
      try {
        j = JSON.parse(raw);
        if (!j || typeof j.title !== 'string' || typeof j.deadline !== 'number') throw new Error();
      } catch {
        env.kv.removeItem(JOURNAL_KEY);
        return false;
      }
      if (j.profileId !== env.profileId()) return false;
      const now = Date.now();
      const fake = (o: Partial<Rollback>): Rollback => ({ id: j.id, timeout: 0, async confirm() {}, async revert() {}, ...o });

      if (j.revertBy === 'device') {
        if (now >= j.deadline) {
          env.kv.removeItem(JOURNAL_KEY);
          notice('rb', '路由器已自动恢复', `上次 App 关闭时「${j.title}」没有确认`);
          return true;
        }
        return begin({ title: j.title, sub: '等路由器自动恢复', rollback: fake({ revertBy: 'device', canRevertNow: false }), onRevert }, j.deadline, { note: RESTART_NOTE });
      }

      const restore = j.restore;
      if (!restore) {
        env.kv.removeItem(JOURNAL_KEY);
        notice('fail', '上次的改动没有恢复', `「${j.title}」没来得及确认，App 没法自动写回，请手动检查`);
        return true;
      }
      const deadline = Math.max(j.deadline, now + RECOVER_SECS * 1000);
      return begin(
        { title: `上次没确认：${j.title}`, sub: '到点写回原来的设置', keep: true, restore, rollback: fake({ revertBy: 'app', revert: () => run(restore) }), onRevert },
        deadline,
      );
    },
  };
}

export type Tx = ReturnType<typeof createTx>;
