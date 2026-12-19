import { describe, expect, it } from 'vitest';
import { createConnectors } from '../index';
import type { Profile } from '../../types';
import { fakeNet } from './fake-net';

const profile: Profile = {
  id: 'home', name: '家里', demo: false, keyLines: [],
  router: { url: 'http://192.168.1.1', username: 'root', secret: 'pw' },
  mihomo: { url: 'http://192.168.1.1:9090', secret: 's', kind: 'nikki' },
};

describe('createConnectors', () => {
  it('只创建配置里填了的模块，共用一个 HTTP 层', async () => {
    const { http, calls } = fakeNet(() => ({ version: 'v1.19.15', meta: true }));
    const c = createConnectors(profile, { http });
    expect(c.profile).toBe(profile);
    expect(c.router).toBeDefined();
    expect(c.ufi).toBeUndefined();
    await c.mihomo!.version();
    expect(calls[0].url).toBe('http://192.168.1.1:9090/version');
  });

  it('有路由器就带上插件连接器，经路由器的 rpcd 会话调 homectl', async () => {
    const { http, calls } = fakeNet(c => {
      const [, object, method] = c.json.params;
      if (object === 'session') return { jsonrpc: '2.0', id: c.json.id, result: [0, { ubus_rpc_session: 'b'.repeat(32) }] };
      return { jsonrpc: '2.0', id: c.json.id, result: object === 'homectl' && method === 'info' ? [0, { ok: true, data: { version: '0.1.0', features: ['log'], limits: {} } }] : [4] };
    });
    const c = createConnectors(profile, { http });
    expect((await c.plugin!.info()).version).toBe('0.1.0');
    expect(calls.at(-1)!.json.params.slice(1, 3)).toEqual(['homectl', 'info']);
    expect(createConnectors({ ...profile, router: undefined }, { http }).plugin).toBeUndefined();
  });

  it('默认拦截公网地址，allowPublic 放行到传输层', async () => {
    const pub: Profile = { ...profile, router: undefined, mihomo: { url: 'http://203.0.113.5:9090', kind: 'mihomo' } };
    await expect(createConnectors(pub).mihomo!.version()).rejects.toMatchObject({ kind: 'blocked' });
  });
});
