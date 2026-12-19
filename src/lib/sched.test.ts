import { describe, expect, it } from 'vitest';
import { buildCron, cronNext, describeAction, describeStep, parseStep, sceneImpact, stepOf } from './sched';

const at = (s: string) => new Date(s).getTime();

describe('cronNext', () => {
  it('每天固定时间：今天没到就是今天，过了就是明天', () => {
    expect(cronNext('30 7 * * *', at('2026-11-21T07:00:00'))).toBe(at('2026-11-21T07:30:00'));
    expect(cronNext('30 7 * * *', at('2026-11-21T08:00:00'))).toBe(at('2026-11-22T07:30:00'));
  });

  it('工作日、列表、步长', () => {
    // 2026-11-21 是周六
    expect(cronNext('0 9 * * 1-5', at('2026-11-21T10:00:00'))).toBe(at('2026-11-23T09:00:00'));
    expect(cronNext('0 3,20 * * *', at('2026-11-21T04:00:00'))).toBe(at('2026-11-21T20:00:00'));
    expect(cronNext('*/30 * * * *', at('2026-11-21T04:10:00'))).toBe(at('2026-11-21T04:30:00'));
    expect(cronNext('0 5 * * 0', at('2026-11-21T06:00:00'))).toBe(at('2026-11-22T05:00:00'));
  });

  it('写错的表达式返回 undefined', () => {
    expect(cronNext('bad', 0)).toBeUndefined();
    expect(cronNext('0 25 * * *', 0)).toBeUndefined();
  });
});

describe('buildCron', () => {
  it('时间 + 重复方式', () => {
    expect(buildCron('01:05', 'daily')).toEqual({ cron: '5 1 * * *', schedule: '每天 01:05' });
    expect(buildCron('09:00', 'workday')).toEqual({ cron: '0 9 * * 1-5', schedule: '工作日 09:00' });
    expect(buildCron('10:30', 'weekend')).toEqual({ cron: '30 10 * * 0,6', schedule: '周末 10:30' });
    expect(buildCron('05:00', 'sunday')).toEqual({ cron: '0 5 * * 0', schedule: '每周日 05:00' });
    expect(buildCron('25:00', 'daily')).toBeNull();
  });
});

describe('场景步骤', () => {
  it('stepOf / parseStep 互逆', () => {
    const steps = [
      { kind: 'mode', mode: 'global' }, { kind: 'select', group: '🎨 G', node: '节点 A' },
      { kind: 'wifi', band: '2g', on: false }, { kind: 'block', mac: 'AA:BB:CC:00:00:01', on: true },
    ] as const;
    for (const st of steps) expect(parseStep(stepOf(st))).toEqual(st);
    expect(parseStep('exec:x')).toBeNull();
  });

  it('describeStep：给确认面板看的话，暂停设备用名字', () => {
    expect(describeStep('mode:direct')).toEqual(['x', '代理模式 → 直连（所有设备走本地出口）']);
    expect(describeStep('select:G|N')).toEqual(['i', 'G → N']);
    expect(describeStep('wifi:all:off')).toEqual(['w', '关闭全部 Wi-Fi（连着的设备会断开）']);
    expect(describeStep('block:AA:BB:CC:00:00:01:on', mac => (mac === 'AA:BB:CC:00:00:01' ? '电视' : undefined))).toEqual(['i', '暂停 电视 上网']);
  });

  it('sceneImpact：有危险步骤时标记 hazard', () => {
    expect(sceneImpact(['mode:rule', 'select:G|N']).hazard).toBe(false);
    expect(sceneImpact(['mode:direct']).hazard).toBe(true);
  });

  it('describeAction：定时任务做什么', () => {
    expect(describeAction('wifi:all:off', [])).toBe('关闭全部 Wi-Fi');
    expect(describeAction('scene:s_0123456789ab', [{ id: 's_0123456789ab', name: '专注' }])).toBe('切到场景「专注」');
    expect(describeAction('backup', [])).toBe('备份路由器配置');
  });
});
