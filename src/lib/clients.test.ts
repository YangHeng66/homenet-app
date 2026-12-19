import { describe, expect, it } from 'vitest';
import { applyControls, markSelf } from './clients';
import type { ClientControl, RouterClient } from './types';

const base = (o: Partial<RouterClient>): RouterClient => ({
  mac: 'AA:BB:CC:00:00:01', ip: '192.168.1.20', name: 'android-1', kind: 'phone', link: '5g',
  rate: { down: 0, up: 0 }, staticLease: false, online: true, ...o,
});
const ctl = (o: Partial<ClientControl>): ClientControl => ({ mac: 'AA:BB:CC:00:00:01', policy: 'rule', limitMbps: 0, blocked: false, topDomains: [], ...o });

describe('applyControls', () => {
  it('有备注时显示备注，主机名留在 hostname', () => {
    const [c] = applyControls([base({})], [ctl({ note: '客厅电视' })]);
    expect(c.name).toBe('客厅电视');
    expect(c.hostname).toBe('android-1');
  });

  it('插件给了速率和今日用量就用插件的', () => {
    const [c] = applyControls([base({ todayBytes: undefined })], [ctl({ rate: { down: 2000, up: 10 }, todayBytes: 99 })]);
    expect(c.rate).toEqual({ down: 2000, up: 10 });
    expect(c.todayBytes).toBe(99);
  });

  it('没有对应控制项的设备原样返回', () => {
    const c0 = base({ mac: 'AA:BB:CC:00:00:09' });
    expect(applyControls([c0], [ctl({ note: 'x' })])[0]).toBe(c0);
  });

  it('设备猜测类型不因备注改变', () => {
    const [c] = applyControls([base({ kind: 'tv' })], [ctl({ note: 'iPhone 备用机' })]);
    expect(c.kind).toBe('tv');
  });
});

describe('markSelf', () => {
  it('IP 等于手机 Wi-Fi 地址的那台标成本机', () => {
    const list = markSelf([base({}), base({ mac: 'AA:BB:CC:00:00:02', ip: '192.168.1.21' })], '192.168.1.21');
    expect(list.map(c => !!c.isSelf)).toEqual([false, true]);
  });

  it('没有手机地址时保持连接器原来的判断', () => {
    const list = [base({ isSelf: true })];
    expect(markSelf(list, undefined)).toBe(list);
  });
});
