import { describe, expect, it } from 'vitest';
import { maskIp } from './format';

describe('maskIp', () => {
  it('IPv4 遮后两位', () => expect(maskIp('203.0.113.24')).toBe('203.0.x.x'));
  it('IPv6 只留前两组', () => expect(maskIp('2001:db8:1:2::5')).toBe('2001:db8:…'));
  it('不是 IP 的原样返回', () => expect(maskIp('未知')).toBe('未知'));
});
