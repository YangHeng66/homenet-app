/*
 * Tailscale 备用地址：局域网地址连不上（network / timeout）时，把同一个请求改发到备用地址。
 * 给没在路由器上开子网路由的人用：手机开着 Tailscale 时，用路由器的 100.x 或 MagicDNS 名字访问。
 * 开了子网路由的话局域网地址在外面也能直接用，不需要填。
 *
 * 切过去以后一直用备用地址，每 60 秒先试一次局域网地址，回到家自动切回来。
 * rpcd 会话、UFI 签名都和主机名无关，换地址不用重新登录。
 */
import { ConnectorError } from '../errors';
import type { Http } from './http';

const RETRY_LAN_MS = 60_000;
const trim = (u: string) => u.replace(/\/+$/, '');

export interface Failover {
  http: Http;
  /** 最近一次成功走的是哪个地址 */
  via(): 'lan' | 'remote';
}

export function withFailover(http: Http, primary: string, remote: string | undefined): Failover {
  if (!remote) return { http, via: () => 'lan' };
  const lan = trim(primary), alt = trim(remote);
  let onRemote = false;
  let switchedAt = 0;

  const isMine = (url: string) => url === lan || url.startsWith(lan + '/') || url.startsWith(lan + '?');
  const swap = (url: string) => alt + url.slice(lan.length);
  const unreachable = (e: unknown) => e instanceof ConnectorError && (e.kind === 'network' || e.kind === 'timeout');

  const wrapped: Http = async req => {
    if (!isMine(req.url)) return http(req);
    if (onRemote && Date.now() - switchedAt < RETRY_LAN_MS) return http({ ...req, url: swap(req.url) });
    try {
      // 在外面时每分钟试一次局域网地址，不等满默认超时
      const r = await http(onRemote ? { ...req, timeoutMs: Math.min(req.timeoutMs ?? 3000, 3000) } : req);
      onRemote = false;
      return r;
    } catch (e) {
      if (!unreachable(e)) throw e;
      const r = await http({ ...req, url: swap(req.url) });
      onRemote = true;
      switchedAt = Date.now();
      return r;
    }
  };
  return { http: wrapped, via: () => (onRemote ? 'remote' : 'lan') };
}
