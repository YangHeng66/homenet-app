/*
 * 远程访问的状态，现在经哪条路连。三种用法：
 * - 远程通道：路由器反向连到自己的服务器，手机不用开 VPN。地址和密钥在家时从路由器插件里取一次；
 * - 路由器开了子网路由：手机开着 Tailscale 时，局域网地址在外面照样能用，App 不用改任何东西；
 * - 没开子网路由：配置里给模块填 Tailscale 备用地址，局域网地址连不上时自动改用（connectors/failover.ts）。
 */
import { conn, store as s } from './store.svelte';
import { netInfo, type NetInfo } from './notify.svelte';
import type { Gateway, TailscaleInfo } from './types';

export const remote = $state({
  phone: null as NetInfo | null,
  router: null as TailscaleInfo | null,
  routerErr: false,
  /** 路由器上配好的远程通道；null：没配、没装插件或者读不到 */
  offer: null as (Gateway & { running: boolean }) | null,
  checkedAt: 0,
});

export async function refreshRemote() {
  const [phone, gw, router] = await Promise.all([
    netInfo(),
    conn.plugin && s.has('gateway') ? conn.plugin.gateway().catch(() => null) : Promise.resolve(null),
    conn.router ? conn.router.tailscale().catch(() => null) : Promise.resolve(null),
  ]);
  remote.phone = phone;
  remote.offer = gw?.enabled ? { url: gw.url, secret: gw.key, running: gw.running } : null;
  remote.router = router;
  remote.routerErr = !!conn.router && !router;
  remote.checkedAt = Date.now();
}

export type Route = 'home' | 'subnet' | 'alt' | 'unknown';

/** 现在经哪条路连到家里：在家 / Tailscale 子网路由 / 备用地址（远程通道或 Tailscale） / 说不准（浏览器里读不到手机网络） */
export function route(): Route {
  const via = conn.via?.() ?? {};
  if (Object.values(via).includes('remote')) return 'alt';
  const p = remote.phone;
  if (!p) return 'unknown';
  if (!p.wifi && p.tailscaleIp) return 'subnet';
  return p.wifi ? 'home' : 'unknown';
}

/** 手机不在家里网络：出口核对只在手机流量经过家里 mihomo 时才准，这时跳过 */
export const isAway = () => { const r = route(); return r === 'subnet' || r === 'alt'; };

/** 路由器 LAN 网段，给步骤说明用（来自设备，不写死） */
export function lanSubnet(): string {
  const ip = s.status?.lanIp;
  const m = ip && /^(\d+\.\d+\.\d+)\.\d+$/.exec(ip);
  return m ? `${m[1]}.0/24` : '<局域网网段>';
}
