import { describe, expect, it } from 'vitest';
import { buildWatchConfig, evaluate, observeHealth, type WatchRules } from './watch';
import type { Profile } from './types';
import { ufiAuth } from './connectors/ufi';

const rules: WatchRules = { offline: true, tempAbove: 60, exitExpect: '198.51.100.7', lineName: 'AI 专线' };
const all = { router: true, mihomo: true, ufi: true };

describe('设备掉线', () => {
  it('别的设备连得上、这台连不上：提醒', () => {
    const r = evaluate({ online: { ...all, ufi: false } }, rules, []);
    expect(r.active).toEqual(['ufi']);
    expect(r.alerts).toEqual([expect.objectContaining({ key: 'ufi', on: true, title: 'F50 连不上' })]);
  });

  it('全部连不上：多半是手机不在家，不提醒，也不改变之前的状态', () => {
    expect(evaluate({ online: { router: false, mihomo: false, ufi: false } }, rules, [])).toEqual({ active: [], alerts: [] });
    expect(evaluate({ online: { router: false, mihomo: false } }, rules, ['mihomo'])).toEqual({ active: ['mihomo'], alerts: [] });
  });

  it('只配了一台设备时没法区分，不提醒', () => {
    expect(evaluate({ online: { router: false } }, rules, []).alerts).toEqual([]);
  });

  it('已经提醒过的不重复提醒', () => {
    const r = evaluate({ online: { ...all, mihomo: false } }, rules, ['mihomo']);
    expect(r.active).toEqual(['mihomo']);
    expect(r.alerts).toEqual([]);
  });

  it('恢复时发一条恢复提醒', () => {
    const r = evaluate({ online: all }, rules, ['router']);
    expect(r.active).toEqual([]);
    expect(r.alerts).toEqual([expect.objectContaining({ key: 'router', on: false, title: '路由器恢复了' })]);
  });

  it('关掉掉线提醒时不判断', () => {
    expect(evaluate({ online: { ...all, ufi: false } }, { ...rules, offline: false }, []).active).toEqual([]);
  });
});

describe('F50 温度', () => {
  it('达到门限提醒', () => {
    const r = evaluate({ online: all, temp: 61.5 }, rules, []);
    expect(r.alerts[0]).toMatchObject({ key: 'temp', on: true, title: 'F50 温度 61.5°' });
  });

  it('降到门限以下 3° 才算恢复，避免来回跳', () => {
    expect(evaluate({ online: all, temp: 58 }, rules, ['temp']).active).toEqual(['temp']);
    const r = evaluate({ online: all, temp: 57 }, rules, ['temp']);
    expect(r.active).toEqual([]);
    expect(r.alerts[0]).toMatchObject({ key: 'temp', on: false });
  });

  it('读不到温度时保持原状态', () => {
    expect(evaluate({ online: all }, rules, ['temp']).active).toEqual(['temp']);
  });

  it('门限为空时不判断', () => {
    expect(evaluate({ online: all, temp: 90 }, { ...rules, tempAbove: null }, []).active).toEqual([]);
  });
});

describe('重点线路出口', () => {
  it('出口不是期望的 IP：提醒', () => {
    const r = evaluate({ online: all, exitIp: '203.0.113.9' }, rules, []);
    expect(r.alerts[0]).toMatchObject({ key: 'exit', on: true, title: 'AI 专线 出口不对' });
    expect(r.alerts[0].body).toContain('203.0.113.9');
  });

  it('出口对了：恢复', () => {
    const r = evaluate({ online: all, exitIp: '198.51.100.7' }, rules, ['exit']);
    expect(r.active).toEqual([]);
    expect(r.alerts[0]).toMatchObject({ key: 'exit', on: false });
  });

  it('没核对到出口时保持原状态；没填期望 IP 时不判断', () => {
    expect(evaluate({ online: all }, rules, ['exit']).active).toEqual(['exit']);
    expect(evaluate({ online: all, exitIp: '203.0.113.9' }, { ...rules, exitExpect: undefined }, []).active).toEqual([]);
  });
});

describe('observeHealth：把各模块最近一次的结果换成在线 / 离线', () => {
  it('连不上和超时算离线，密码不对等说明设备在线', () => {
    expect(observeHealth({
      router: 'ok',
      mihomo: { kind: 'timeout', title: '', hint: '', action: 'retry' },
      ufi: { kind: 'auth', title: '', hint: '', action: 'edit' },
    }, ['router', 'mihomo', 'ufi'])).toEqual({ router: true, mihomo: false, ufi: true });
  });

  it('还没结果的模块不算', () => {
    expect(observeHealth({ router: { kind: 'network', title: '', hint: '', action: 'retry' } }, ['router', 'ufi'])).toEqual({ router: false });
  });
});

describe('buildWatchConfig：交给原生后台任务的配置', () => {
  const p: Profile = {
    id: 'p1', name: '家', demo: false,
    router: { url: 'http://192.168.1.1', username: 'root', secret: 'routerpw' },
    mihomo: { url: 'http://192.168.1.1:9090', secret: 'apisecret', kind: 'nikki' },
    ufi: { url: 'http://192.168.0.1:2333', secret: ' ufipw ' },
    keyLines: [{ id: 'k', name: 'AI 专线', group: 'AI', domains: [], expectIp: '198.51.100.7', checkUrl: 'https://example.com/ip' }],
  };

  it('只带地址和 UFI 口令的哈希，不带路由器密码和 mihomo secret', () => {
    const c = buildWatchConfig(p, rules);
    expect(c.router).toBe('http://192.168.1.1');
    expect(c.mihomo).toBe('http://192.168.1.1:9090/version');
    expect(c.ufi).toEqual({ url: 'http://192.168.0.1:2333', token: ufiAuth('ufipw') });
    expect(JSON.stringify(c)).not.toContain('routerpw');
    expect(JSON.stringify(c)).not.toContain('apisecret');
    expect(JSON.stringify(c)).not.toContain('ufipw');
    expect(c.exit).toEqual({ url: 'https://example.com/ip', expect: '198.51.100.7', name: 'AI 专线' });
    expect(c.rules).toEqual({ offline: true, tempAbove: 60 });
    expect(c.profile).toBe('家');
  });

  it('关掉出口提醒或没填核对地址时不带 exit', () => {
    expect(buildWatchConfig(p, { ...rules, exitExpect: undefined }).exit).toBeUndefined();
    expect(buildWatchConfig({ ...p, keyLines: [] }, rules).exit).toBeUndefined();
  });
});
