import { describe, expect, it, vi } from 'vitest';
import { withFailover } from '../failover';
import { ConnectorError } from '../../errors';
import type { Http, HttpRequest } from '../http';

const ok = (url: string) => ({ status: 200, headers: {}, data: url });

function fake(down: Set<string>) {
  const seen: string[] = [];
  const http: Http = async (req: HttpRequest) => {
    seen.push(req.url);
    const host = new URL(req.url).host;
    if (down.has(host)) throw new ConnectorError('network', 'down');
    return ok(req.url);
  };
  return { http, seen };
}

describe('withFailover：局域网地址连不上时改用 Tailscale 地址', () => {
  it('局域网地址正常时只用它', async () => {
    const { http, seen } = fake(new Set());
    const f = withFailover(http, 'http://192.168.1.1', 'http://100.64.0.5');
    await f.http({ url: 'http://192.168.1.1/ubus' });
    expect(seen).toEqual(['http://192.168.1.1/ubus']);
    expect(f.via()).toBe('lan');
  });

  it('连不上就换 Tailscale 地址重发一次，路径和查询串不变', async () => {
    const { http, seen } = fake(new Set(['192.168.1.1']));
    const f = withFailover(http, 'http://192.168.1.1', 'http://100.64.0.5');
    const r = await f.http({ url: 'http://192.168.1.1/ubus?x=1' });
    expect(r.data).toBe('http://100.64.0.5/ubus?x=1');
    expect(seen).toEqual(['http://192.168.1.1/ubus?x=1', 'http://100.64.0.5/ubus?x=1']);
    expect(f.via()).toBe('remote');
  });

  it('切过去以后直接用 Tailscale 地址，不再每次先等局域网超时', async () => {
    const { http, seen } = fake(new Set(['192.168.1.1']));
    const f = withFailover(http, 'http://192.168.1.1', 'http://100.64.0.5');
    await f.http({ url: 'http://192.168.1.1/a' });
    seen.length = 0;
    await f.http({ url: 'http://192.168.1.1/b' });
    expect(seen).toEqual(['http://100.64.0.5/b']);
  });

  it('过 60 秒再试一次局域网地址，回到家自动切回来', async () => {
    vi.useFakeTimers();
    const down = new Set(['192.168.1.1']);
    const { http, seen } = fake(down);
    const f = withFailover(http, 'http://192.168.1.1', 'http://100.64.0.5');
    await f.http({ url: 'http://192.168.1.1/a' });
    down.clear();
    vi.advanceTimersByTime(61_000);
    seen.length = 0;
    await f.http({ url: 'http://192.168.1.1/b' });
    expect(seen).toEqual(['http://192.168.1.1/b']);
    expect(f.via()).toBe('lan');
    vi.useRealTimers();
  });

  it('密码不对、HTTP 错误这类不换地址', async () => {
    const seen: string[] = [];
    const http: Http = async req => { seen.push(req.url); throw new ConnectorError('auth', 'no'); };
    const f = withFailover(http, 'http://192.168.1.1', 'http://100.64.0.5');
    await expect(f.http({ url: 'http://192.168.1.1/a' })).rejects.toMatchObject({ kind: 'auth' });
    expect(seen).toHaveLength(1);
  });

  it('两个都连不上：抛 Tailscale 那次的错误', async () => {
    const { http } = fake(new Set(['192.168.1.1', '100.64.0.5']));
    const f = withFailover(http, 'http://192.168.1.1', 'http://100.64.0.5');
    await expect(f.http({ url: 'http://192.168.1.1/a' })).rejects.toMatchObject({ kind: 'network' });
  });

  it('不是这个设备的地址（比如出口核对）原样发', async () => {
    const { http, seen } = fake(new Set(['192.168.1.1']));
    const f = withFailover(http, 'http://192.168.1.1', 'http://100.64.0.5');
    await f.http({ url: 'https://example.com/ip' });
    expect(seen).toEqual(['https://example.com/ip']);
  });

  it('没有备用地址时就是原来的 http', () => {
    const { http } = fake(new Set());
    expect(withFailover(http, 'http://192.168.1.1', undefined).http).toBe(http);
  });
});
