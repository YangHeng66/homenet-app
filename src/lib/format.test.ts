import { describe, expect, it } from 'vitest';
import { commonPrefix, maskIp } from './format';

describe('maskIp', () => {
  it('IPv4 遮后两位', () => expect(maskIp('203.0.113.24')).toBe('203.0.x.x'));
  it('IPv6 只留前两组', () => expect(maskIp('2001:db8:1:2::5')).toBe('2001:db8:…'));
  it('不是 IP 的原样返回', () => expect(maskIp('未知')).toBe('未知'));
});

describe('commonPrefix', () => {
  it('切到最后一个分隔符', () => {
    expect(commonPrefix(['ResiUX-中转-VLESS', 'ResiUX-中转-HY2', 'ResiUX-VLESS', 'ResiUX-HY2'])).toBe('ResiUX-');
    expect(commonPrefix(['HomeA-1', 'HomeB-1'])).toBe('');
  });
  it('只有一个、没有共同开头、切完就没了的不切', () => {
    expect(commonPrefix(['A-1'])).toBe('');
    expect(commonPrefix(['甲-1', '乙-1'])).toBe('');
    expect(commonPrefix(['US-', 'US-1'])).toBe('');
  });
});
