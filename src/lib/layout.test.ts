import { describe, expect, it } from 'vitest';
import { dropSide, HOME_CARDS, mergeOrder, moveCard } from './layout';

describe('mergeOrder', () => {
  it('没存过就是默认顺序', () => { for (const v of [undefined, null, 'x', []]) expect(mergeOrder(v)).toEqual([...HOME_CARDS]); });
  it('存过的原样用，不认识的和重复的丢掉', () => {
    const r = mergeOrder(['controls', 'gone', 'topo', 'controls', ...HOME_CARDS.filter(k => k !== 'topo' && k !== 'controls')]);
    expect(r.slice(0, 2)).toEqual(['controls', 'topo']);
    expect([...r].sort()).toEqual([...HOME_CARDS].sort());
  });
  it('新加的卡片放到默认前一张的后面', () => {
    const old = ['speed', 'topo', ...HOME_CARDS.filter(k => !['speed', 'topo', 'controls'].includes(k))];
    const r = mergeOrder(old);
    expect(r.indexOf('controls')).toBe(r.indexOf(HOME_CARDS[HOME_CARDS.indexOf('controls') - 1]) + 1);
  });
});

describe('moveCard', () => {
  it('挪到前面、后面', () => {
    expect(moveCard(['topo', 'speed', 'usage'], 'usage', 'topo', false)).toEqual(['usage', 'topo', 'speed']);
    expect(moveCard(['topo', 'speed', 'usage'], 'topo', 'speed', true)).toEqual(['speed', 'topo', 'usage']);
  });
});

describe('dropSide', () => {
  const b = (left: number, top: number, width = 100, height = 100) => ({ left, top, width, height });
  it('往下拖：过了目标中线才换', () => {
    expect(dropSide(true, b(0, 0, 200), b(0, 110, 200), 50, 130)).toBeNull();
    expect(dropSide(true, b(0, 0, 200), b(0, 110, 200), 50, 170)).toBe('after');
  });
  it('换完以后手指还在原处，不会马上换回去', () => expect(dropSide(false, b(0, 110, 200), b(0, 0, 200, 105), 50, 100)).toBeNull());
  it('并排的小卡片看左右', () => {
    expect(dropSide(true, b(0, 0), b(110, 0), 130, 90)).toBeNull();
    expect(dropSide(true, b(0, 0), b(110, 0), 180, 10)).toBe('after');
  });
});
