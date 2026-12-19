import { describe, expect, it } from 'vitest';
import { autoKeyLine, resolveNode } from './keyline';
import type { ProxyGroup } from './types';

const g = (name: string, now = '', type: ProxyGroup['type'] = 'Selector') => ({ name, now, type, all: [now] }) as ProxyGroup;

describe('autoKeyLine：没设重点线路时默认用 AI 分组', () => {
  it.each(['🤖 AI', '🤖AI', 'AI 专线', 'ai'])('%s', n => expect(autoKeyLine([g('🌐 默认出口'), g(n)])?.group).toBe(n));
  it('名字里碰巧有 ai 两个字母的不算', () => expect(autoKeyLine([g('Taiwan'), g('Main Proxy'), g('Email')])).toBeUndefined());
  it('没有 AI 分组时退到 Claude / ChatGPT 分组', () => expect(autoKeyLine([g('🤖 Claude')])?.group).toBe('🤖 Claude'));
});

describe('resolveNode', () => {
  const gs = [g('🤖 AI', '🏠 家宽自动'), g('🏠 家宽自动', 'HY2-1', 'Fallback'), g('环', '环')];
  it('穿过嵌套分组', () => expect(resolveNode(gs, '🤖 AI')).toBe('HY2-1'));
  it('直接选了节点', () => expect(resolveNode(gs, 'HY2-1')).toBe('HY2-1'));
  it('分组互相指向时不死循环', () => expect(resolveNode(gs, '环')).toBeUndefined());
});
