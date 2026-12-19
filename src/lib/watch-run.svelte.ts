/*
 * 定期检查的运行部分：
 * - 前台：App 打开时每 30 秒用 store 里已有的数据判定一次（出口每 10 分钟核对一次），不额外请求设备；
 * - 后台（提醒方式选“后台检查”）：把配置交给原生 JobScheduler 任务，最短每 15 分钟一次，App 被杀也照常跑。
 * 两边共用一份“当前异常项”，同一件事不会前台、后台各提醒一次。
 */
import { conn, keyLine, settings, saveSettings, store as s, checkKeyLine, keyLineMember, type NotifyMode } from './store.svelte';
import { buildWatchConfig, evaluate, observeHealth, type WatchKey, type WatchRules } from './watch';
import { alertNotify, ensurePermission, watchNative, type WatchStatus } from './notify.svelte';
import { toast } from './ui.svelte';
import type { ModuleKey } from './session';
import { isAway } from './remote.svelte';

const FG_EVERY = 30_000;
const EXIT_EVERY = 600_000;

export const watchState = $state({
  lastAt: 0,
  active: [] as WatchKey[],
  bg: null as WatchStatus | null,
});

const activeKey = () => `homenet.watch.active.${conn.profile.id}`;
function loadActive(): WatchKey[] {
  try { return JSON.parse(localStorage.getItem(activeKey()) || '[]'); } catch { return []; }
}
function saveActive(keys: WatchKey[]) {
  try { localStorage.setItem(activeKey(), JSON.stringify(keys)); } catch { /* 隐私模式等 */ }
}

export function watchRules(): WatchRules {
  const w = settings.watch;
  return {
    offline: w.offline,
    tempAbove: conn.ufi ? w.temp : null,
    exitExpect: w.exit && keyLine.checkUrl ? keyLine.expectIp : undefined,
    lineName: keyLine.name,
  };
}

const mods = (): ModuleKey[] => (['router', 'mihomo', 'ufi'] as ModuleKey[]).filter(m => conn[m]);

let lastFg = 0;
let lastExit = 0;

/** 判定一次。force：不管节流（“立即检查”按钮），出口也重新核对 */
export async function runWatch(force = false): Promise<number> {
  const now = Date.now();
  if (!force && now - lastFg < FG_EVERY) return 0;
  lastFg = now;
  const rules = watchRules();
  // 在外面（经 Tailscale）时手机流量不过家里的 mihomo：装了插件就让路由器去核对，没装就不核对、保持上次的判断
  const away = isAway();
  const viaRouter = away && s.has('exit-check');
  if ((!away || viaRouter) && rules.exitExpect && conn.mihomo && (force || now - lastExit > EXIT_EVERY)) {
    lastExit = now;
    await checkKeyLine(viaRouter).catch(() => null);
  }
  const member = keyLineMember();
  const obs = {
    online: observeHealth(s.health, mods()),
    temp: s.ufi?.temps.board,
    exitIp: member && (!away || viaRouter) ? s.exits[member]?.ip : undefined,
  };
  const r = evaluate(obs, rules, watchState.active);
  watchState.active = r.active;
  watchState.lastAt = now;
  saveActive(r.active);
  watchNative.setActive(r.active);
  const mode = settings.watch.mode;
  for (const a of r.alerts) {
    if (mode === 'app') toast(a.title);
    else alertNotify(a);
  }
  return r.alerts.length;
}

/** 当前配置和设置交给原生后台任务；不是“后台检查”或演示模式时停掉 */
export async function syncWatch() {
  const on = settings.watch.mode === 'bg' && !conn.profile.demo;
  try {
    await watchNative.set(on ? buildWatchConfig(conn.profile, watchRules()) : null);
    watchState.bg = await watchNative.status();
  } catch (e) {
    console.warn('watch', e);
  }
}

/** 切换配置后：读上次的异常项（含后台任务记下的），再同步后台任务 */
export async function initWatch() {
  lastFg = 0; lastExit = 0;
  watchState.lastAt = 0;
  const bg = await watchNative.status();
  watchState.bg = bg;
  watchState.active = bg?.active?.length ? bg.active : loadActive();
  await syncWatch();
}

export async function setNotifyMode(m: NotifyMode) {
  if (m !== 'app' && !(await ensurePermission(true))) {
    toast('没有通知权限：到系统设置 → 应用 → HomeNet 里打开通知');
    return;
  }
  settings.watch.mode = m;
  saveSettings();
  await syncWatch();
  if (m === 'bg') toast(conn.profile.demo ? '演示模式不在后台检查，换成真实配置后生效' : '已开启后台检查：最短每 15 分钟一次');
}

export async function changeWatch(patch: Partial<typeof settings.watch>) {
  Object.assign(settings.watch, patch);
  saveSettings();
  await syncWatch();
}

export async function checkNowAction() {
  const n = await runWatch(true);
  if (settings.watch.mode === 'bg') await watchNative.runNow().catch(() => {});
  if (!n) toast(watchState.active.length ? `仍有 ${watchState.active.length} 项异常，已经提醒过` : '检查完了，一切正常');
}
