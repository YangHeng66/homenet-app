import { describe, expect, it } from 'vitest';
import { usageView } from './usage';

const GB = 1024 ** 3;
const at = (y: number, m: number, d: number) => new Date(y, m - 1, d, 12).getTime();

describe('usageView', () => {
  it('按自然月（1 号重置）：本期 = 本月合计，按日均推算月底', () => {
    const v = usageView({ daily: [2 * GB, 4 * GB, 3 * GB], quota: 100 * GB, resetDay: 1 }, at(2026, 11, 3));
    expect(v.used).toBe(9 * GB);
    expect(v.elapsed).toBe(3);
    expect(v.length).toBe(30);
    expect(v.forecast).toBe(90 * GB);
    expect(v.over).toBe(false);
    expect(v.pct).toBeCloseTo(9);
  });

  it('25 号重置：用插件给的本期已用和开始日', () => {
    const v = usageView({ daily: [1 * GB, 1 * GB], quota: 50 * GB, resetDay: 25, cycleStart: '2026-10-25', cycleUsed: 18 * GB }, at(2026, 11, 2));
    expect(v.used).toBe(18 * GB);
    expect(v.elapsed).toBe(9);
    expect(v.length).toBe(31);
    expect(v.forecast).toBe(62 * GB);
    expect(v.over).toBe(true);
    expect(v.endLabel).toBe('11 月 24 日');
  });

  it('没设套餐时不算百分比、不判断超额', () => {
    const v = usageView({ daily: [5 * GB], quota: 0, resetDay: 1 }, at(2026, 11, 1));
    expect(v.pct).toBeNull();
    expect(v.over).toBe(false);
  });
});
