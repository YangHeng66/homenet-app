/* 全局浮层：确认面板、底部详情面板、回滚倒计时坞的状态、toast */
import type { ImpactLine, Profile } from './types';
import type { TxView } from './tx';
import type { SharedProfile } from './share';
import type { IconName } from './icons';

export interface AskOptions {
  title: string;
  what: string;
  impact: ImpactLine[];
  /** 危险操作：黄黑警示条 + 长按确认 */
  hz?: boolean;
  ok?: string;
  icon?: IconName;
}

export type SheetState = { kind: 'client'; mac: string } | { kind: 'newtask' } | { kind: 'scene'; id?: string };

/** 盖住整个 App 的页面：设置向导、配置列表、导出、导入 */
export type Screen =
  | { kind: 'wizard'; base?: Profile; prefill?: SharedProfile }
  | { kind: 'profiles' }
  | { kind: 'export'; profile: Profile }
  | { kind: 'import' };

export const ui = $state({
  confirm: null as (AskOptions & { resolve: (ok: boolean) => void }) | null,
  sheet: null as SheetState | null,
  toast: '',
  toastOn: false,
  /** 回滚倒计时坞，由 src/lib/txn.svelte.ts 的事务层驱动 */
  dock: null as TxView | null,
  screen: null as Screen | null,
  /** 首页正在调整卡片顺序 */
  homeEdit: false,
});

/** 全屏页面自己处理返回键（比如向导退回上一步），返回 false 表示交给外层关闭页面 */
let screenBack: (() => boolean) | null = null;
export function onScreenBack(fn: (() => boolean) | null) { screenBack = fn; }

/** 页面栈：从配置页打开导出、向导后，返回回到配置页 */
const stack: Screen[] = [];
export function openScreen(sc: Screen) {
  if (ui.screen) stack.push(ui.screen);
  ui.sheet = null;
  ui.screen = sc;
  scrollTo({ top: 0 });
}
export function closeScreen() { screenBack = null; ui.screen = stack.pop() ?? null; }
export function closeAllScreens() { stack.length = 0; screenBack = null; ui.screen = null; }

let toastTimer: ReturnType<typeof setTimeout> | undefined;
export function toast(msg: string) {
  ui.toast = msg;
  ui.toastOn = true;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (ui.toastOn = false), 2200);
}

export function ask(opts: AskOptions): Promise<boolean> {
  ui.confirm?.resolve(false);
  return new Promise(resolve => {
    ui.confirm = { hz: true, ...opts, resolve };
  });
}

export function closeAsk(ok = false) {
  const c = ui.confirm;
  if (!c) return;
  ui.confirm = null;
  c.resolve(ok);
}

export function openSheet(s: SheetState) { ui.sheet = s; }
export function closeSheet() { ui.sheet = null; }

/** 返回键依次关闭：确认面板 → 详情面板 → 全屏页面（先让页面自己退一步） */
export function closeTopLayer(): boolean {
  if (ui.confirm) { closeAsk(false); return true; }
  if (ui.sheet) { closeSheet(); return true; }
  if (screenBack?.()) return true;
  if (ui.screen) { closeScreen(); return true; }
  if (ui.homeEdit) { ui.homeEdit = false; return true; }
  return false;
}
