/*
 * 把回滚事务（tx.ts）接到界面：倒计时坞（ui.dock）、系统通知、震动、启动时恢复。
 * App 在后台 / 被杀掉时的行为见 PLAN.md 第 15 节。
 */
import { createTx, type RestoreSpec, type TxSpec } from './tx';
import { ui, toast } from './ui.svelte';
import { conn, profiles, refreshUfi, refreshWifi } from './store.svelte';
import { notifier, onTxAction } from './notify.svelte';
import { haptic } from './native';

const kv = {
  getItem: (k: string) => { try { return localStorage.getItem(k); } catch { return null; } },
  setItem: (k: string, v: string) => { try { localStorage.setItem(k, v); } catch { /* 隐私模式等 */ } },
  removeItem: (k: string) => { try { localStorage.removeItem(k); } catch { /* 同上 */ } },
};

let lastPhase = '';
export const tx = createTx({
  kv,
  notifier,
  profileId: () => profiles.currentId() ?? '',
  onChange(v) {
    ui.dock = v;
    const ph = v?.phase ?? '';
    if (ph !== lastPhase) {
      if (ph === 'ok') haptic.success();
      else if (ph === 'rb' || ph === 'fail') haptic.warn();
      if (ph === 'pending') scrollTo({ top: 0, behavior: 'smooth' });
    }
    lastPhase = ph;
  },
});

export const dockBusy = () => tx.busy();
export const dockKeep = () => tx.keep();
export const dockRevert = () => tx.revert();

/** 开始一个可回滚事务；已有事务进行中时提示并返回 false */
export function startTx(spec: TxSpec): boolean {
  if (tx.start(spec)) return true;
  toast('还有一项更改在等待确认');
  return false;
}

/** 按日志写回旧值（App 被杀后重启时用）。写回本身不再走事务，写完直接确认 */
export async function runRestore(r: RestoreSpec) {
  const u = conn.ufi;
  if (!u) throw new Error('这套配置没有 F50');
  if (r.op === 'ufi.lockBands') await (await u.lockBands(r.arg)).confirm();
  else if (r.op === 'ufi.setRat') await (await u.setRat(r.arg)).confirm();
  else { const rb = await u.setData(r.arg); if (rb) await rb.confirm(); }
}

/** 切换配置后（含冷启动）调用：处理上次没确认就被杀掉的改动 */
export function recoverTx() {
  tx.recover(runRestore, () => Promise.allSettled([refreshWifi(), refreshUfi()]));
}

let wired = false;
/** 通知上的“保留 / 撤销”按钮；回到前台时按截止时间补一拍 */
export function wireTx() {
  if (wired) return;
  wired = true;
  onTxAction(a => (a === 'keep' ? tx.keep() : tx.revert()));
}
