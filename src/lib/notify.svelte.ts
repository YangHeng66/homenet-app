/*
 * 系统通知和后台检查的薄封装。
 * 安卓上走 App 自带的原生插件 HomeNet（android/.../HomeNetPlugin.java，不依赖第三方库）；
 * 浏览器里（vite dev / 演示）没有系统通知，用页面顶部的“通知预览”模拟同样的内容和按钮。
 */
import { registerPlugin, type PluginListenerHandle } from '@capacitor/core';
import { isNative } from './native';
import type { TxNotifier, TxView } from './tx';
import type { WatchAlert, WatchConfig, WatchKey } from './watch';

export interface WatchStatus {
  scheduled: boolean;
  lastRun?: number;
  lastResult?: string;
  active?: WatchKey[];
}

export interface NetInfo {
  wifi: boolean;
  /** Wi-Fi 网卡的 IPv4 */
  wifiIp?: string;
  tailscaleIp?: string;
}

interface HomeNetPlugin {
  permission(o: { request: boolean }): Promise<{ granted: boolean }>;
  showPending(o: { title: string; body: string; deadline: number; canKeep: boolean; canRevert: boolean }): Promise<void>;
  clearPending(): Promise<void>;
  notify(o: { id: number; title: string; body: string; channel: 'alert' | 'result' }): Promise<void>;
  /** config 为空表示停掉后台检查 */
  setWatch(o: { config?: string }): Promise<void>;
  setActive(o: { keys: string[] }): Promise<void>;
  watchStatus(): Promise<WatchStatus>;
  runWatchNow(): Promise<void>;
  /** 手机当前的网络：是否连着 Wi-Fi、Tailscale 分到的 100.x 地址 */
  netInfo(): Promise<NetInfo>;
  saveFile(o: { name: string; data: string; mime?: string }): Promise<{ path: string }>;
  addListener(ev: 'txAction', cb: (e: { action: 'keep' | 'revert' }) => void): Promise<PluginListenerHandle>;
}

const Native = registerPlugin<HomeNetPlugin>('HomeNet');

/* ── 浏览器里的通知预览 ── */
export interface PreviewItem { id: number; title: string; body: string; time: number }
export const preview = $state({
  pending: null as null | { title: string; body: string; deadline: number; canKeep: boolean; canRevert: boolean },
  items: [] as PreviewItem[],
});
let seq = 0;
function previewPush(title: string, body: string) {
  const it = { id: ++seq, title, body, time: Date.now() };
  preview.items = [it, ...preview.items].slice(0, 3);
  setTimeout(() => { preview.items = preview.items.filter(x => x.id !== it.id); }, 6000);
}

const appActive = () => typeof document === 'undefined' || !document.hidden;

let asked = false;
/** 第一次需要通知时向系统要权限（安卓 13 起要运行时授权），之后不再弹 */
export async function ensurePermission(request = true): Promise<boolean> {
  if (!isNative) return true;
  try {
    const { granted } = await Native.permission({ request: request && !asked });
    if (request) asked = true;
    return granted;
  } catch { return false; }
}

const pendingBody = (v: TxView) => v.checking ? '正在检测网络，通了会自动保留' : (v.note ?? v.sub);

export const notifier: TxNotifier = {
  pending(v, deadline) {
    const o = { title: v.title, body: pendingBody(v), deadline, canKeep: v.canKeep, canRevert: v.canRevert };
    if (!isNative) { preview.pending = o; return; }
    ensurePermission().then(ok => { if (ok) Native.showPending(o).catch(() => {}); });
  },
  clear() {
    if (!isNative) { preview.pending = null; return; }
    Native.clearPending().catch(() => {});
  },
  result(title, body) {
    if (!isNative) { previewPush(title, body); return; }
    // 前台时倒计时坞已经显示结果，系统通知只在 App 不在前台时发
    if (!appActive()) Native.notify({ id: 2, title, body, channel: 'result' }).catch(() => {});
  },
};

const ALERT_ID: Record<WatchKey, number> = { router: 11, mihomo: 12, ufi: 13, temp: 14, exit: 15 };

/** 检查发现的异常 / 恢复 → 系统通知（浏览器里进预览） */
export function alertNotify(a: WatchAlert) {
  if (!isNative) { previewPush(a.title, a.body); return; }
  Native.notify({ id: ALERT_ID[a.key], title: a.title, body: a.body, channel: 'alert' }).catch(() => {});
}

export function onTxAction(cb: (action: 'keep' | 'revert') => void) {
  if (!isNative) return;
  Native.addListener('txAction', e => cb(e.action)).catch(() => {});
}

export const watchNative = {
  async set(config: WatchConfig | null) {
    if (!isNative) return;
    await Native.setWatch(config ? { config: JSON.stringify(config) } : {});
  },
  async setActive(keys: WatchKey[]) { if (isNative) await Native.setActive({ keys }).catch(() => {}); },
  async status(): Promise<WatchStatus | null> {
    if (!isNative) return null;
    try { return await Native.watchStatus(); } catch { return null; }
  },
  async runNow() { if (isNative) await Native.runWatchNow(); },
};

/** 存文件到手机“下载/HomeNet”；浏览器里走普通下载。返回给用户看的位置 */
export async function saveFile(name: string, bytes: Uint8Array, mime = 'application/octet-stream'): Promise<string> {
  if (isNative) {
    let bin = '';
    for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
    return (await Native.saveFile({ name, data: btoa(bin), mime })).path;
  }
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: mime }));
  const a = document.createElement('a');
  a.href = url; a.download = name;
  document.body.append(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
  return '浏览器的下载目录';
}

export async function netInfo(): Promise<NetInfo | null> {
  if (!isNative) return null;
  try { return await Native.netInfo(); } catch { return null; }
}
