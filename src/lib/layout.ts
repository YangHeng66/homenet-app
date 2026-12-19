/* 首页卡片的顺序。只存卡片的 key；以后加新卡片时，老用户的顺序里没有它，就放到默认位置的前一张后面。 */
export const HOME_CARDS = ['topo', 'keyline', 'controls', 'scenes', 'speed', 'signal', 'temp', 'usage', 'clients', 'reach'] as const;
export type HomeCard = (typeof HOME_CARDS)[number];

export const CARD_NAME: Record<HomeCard, string> = {
  topo: '实时链路', scenes: '场景', keyline: '重点线路', speed: '网速', signal: '信号',
  temp: '温度', usage: '本月流量', clients: '在线设备', reach: '连通性', controls: '快捷控制',
};

export function mergeOrder(saved: unknown): HomeCard[] {
  const known = new Set<string>(HOME_CARDS);
  const out = [...new Set(Array.isArray(saved) ? saved.filter((k): k is HomeCard => known.has(k as string)) : [])];
  HOME_CARDS.forEach((k, i) => {
    if (out.includes(k)) return;
    const prev = i ? out.indexOf(HOME_CARDS[i - 1]) : -1;
    out.splice(prev + 1, 0, k);
  });
  return out;
}

/** 把 k 挪到 target 的前面或后面 */
export function moveCard(order: HomeCard[], k: HomeCard, target: HomeCard, after: boolean): HomeCard[] {
  if (k === target) return order;
  const out = order.filter(x => x !== k);
  out.splice(out.indexOf(target) + (after ? 1 : 0), 0, k);
  return out;
}

interface Box { left: number; top: number; width: number; height: number }

/**
 * 手指停在 target 上时，拖着的卡片该不该挪、挪到哪边。没过目标的中线就不动，免得大小不一的卡片来回跳。
 * 并排的小卡片看左右，其余看上下。
 */
export function dropSide(dragBefore: boolean, from: Box, target: Box, x: number, y: number): 'before' | 'after' | null {
  const sameRow = Math.abs(from.top - target.top) < Math.min(from.height, target.height) / 2 && from.left !== target.left;
  const past = sameRow ? x > target.left + target.width / 2 : y > target.top + target.height / 2;
  if (dragBefore) return past ? 'after' : null;
  return past ? null : 'before';
}
