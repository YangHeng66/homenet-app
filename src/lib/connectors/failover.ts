/*
 * 备用地址：局域网地址连不上时，把同一个请求改发到备用地址。两种备用地址：
 * - 远程通道（Profile.gateway）：自己的服务器上的 https 地址，每个请求带一把密钥；手机不用开 VPN；
 * - Tailscale 地址（Endpoint.remoteUrl）：手机开着 Tailscale 时用路由器的 100.x 或 MagicDNS 名字。
 *
 * 切过去以后一直用备用地址，每 60 秒先试一次局域网地址，回到家自动切回来。
 * rpcd 会话、UFI 签名都和主机名无关，换地址不用重新登录。
 *
 * 局域网通过之后再超时，先探一下设备还在不在：在就是它自己慢，不能把同一个写操作再发一遍。
 */
import { ConnectorError } from '../errors';
import type { Http } from './http';

const RETRY_LAN_MS = 60_000;
/** 不确定在不在家时，局域网地址最多等这么久 */
const PROBE_MS = 3000;
const trim = (u: string) => u.replace(/\/+$/, '');

export interface Remote {
  url: string;
  headers?: Record<string, string>;
  /** 远程通道是公网 https 地址，只对发往它的请求放行 */
  allowPublic?: boolean;
}

export interface Failover {
  http: Http;
  /** 最近一次成功走的是哪个地址 */
  via(): 'lan' | 'remote';
}

export function withFailover(http: Http, primary: string, remote: Remote | string | undefined): Failover {
  if (!remote) return { http, via: () => 'lan' };
  const alt: Remote = typeof remote === 'string' ? { url: remote } : remote;
  const lan = trim(primary), altUrl = trim(alt.url);
  let state: 'unknown' | 'lan' | 'remote' = 'unknown';
  let switchedAt = 0;

  const isMine = (url: string) => url === lan || url.startsWith(lan + '/') || url.startsWith(lan + '?');
  const unreachable = (e: unknown): e is ConnectorError => e instanceof ConnectorError && (e.kind === 'network' || e.kind === 'timeout');

  const viaRemote: Http = async req => {
    const headers = { ...req.headers, ...alt.headers };
    try {
      return await http({ ...req, url: altUrl + req.url.slice(lan.length), headers, ...(alt.allowPublic ? { allowPublic: true } : {}) });
    } catch (e) {
      // 服务器在、但路由器没连上来时，反向代理回 502 / 503 / 504
      if (alt.allowPublic && e instanceof ConnectorError && e.kind === 'http' && [502, 503, 504].includes(e.status ?? 0))
        throw new ConnectorError('network', '远程服务器在，但家里的路由器没连上来');
      throw e;
    }
  };

  async function lanAlive(): Promise<boolean> {
    try { await http({ url: lan + '/', timeoutMs: PROBE_MS }); return true; } catch (e) { return !unreachable(e); }
  }

  const wrapped: Http = async req => {
    if (!isMine(req.url)) return http(req);
    if (state === 'remote' && Date.now() - switchedAt < RETRY_LAN_MS) return viaRemote(req);
    const sure = state === 'lan';
    try {
      const r = await http(sure ? req : { ...req, timeoutMs: Math.min(req.timeoutMs ?? PROBE_MS, PROBE_MS) });
      state = 'lan';
      return r;
    } catch (e) {
      if (!unreachable(e)) { state = 'lan'; throw e; }
      if (sure && e.kind === 'timeout' && await lanAlive()) throw e;
      const r = await viaRemote(req);
      state = 'remote';
      switchedAt = Date.now();
      return r;
    }
  };
  return { http: wrapped, via: () => (state === 'remote' ? 'remote' : 'lan') };
}
