/* 在线设备列表和路由器插件的数据合并：中文备注、每台设备的速率和今日用量、哪台是这台手机。 */
import type { ClientControl, RouterClient } from './types';

export function applyControls(list: RouterClient[], controls: ClientControl[]): RouterClient[] {
  const by = new Map(controls.map(c => [c.mac, c]));
  return list.map(c => {
    const x = by.get(c.mac);
    if (!x) return c;
    return {
      ...c,
      ...(x.note ? { name: x.note, hostname: c.name } : {}),
      ...(x.rate ? { rate: x.rate } : {}),
      ...(x.todayBytes != null ? { todayBytes: x.todayBytes } : {}),
    };
  });
}

/** 路由器认不出哪台是这台手机，用手机自己 Wi-Fi 网卡的地址对一下 */
export function markSelf(list: RouterClient[], selfIp: string | undefined): RouterClient[] {
  if (!selfIp) return list;
  return list.map(c => (c.ip === selfIp ? { ...c, isSelf: true } : c.isSelf ? { ...c, isSelf: false } : c));
}
