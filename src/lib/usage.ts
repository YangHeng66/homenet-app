/* 流量卡片的计算：本期已用、本期第几天、按日均推算到本期结束、有没有超套餐。 */
import type { UsageMonth } from './types';

export interface UsageView {
  used: number;
  /** 本期已过天数（含今天） */
  elapsed: number;
  /** 本期总天数 */
  length: number;
  forecast: number;
  over: boolean;
  /** 已用占套餐的百分比；没设套餐为 null */
  pct: number | null;
  /** 本期最后一天，例如 “11 月 24 日” */
  endLabel: string;
}

const DAY = 86_400_000;
const dim = (y: number, m0: number) => new Date(y, m0 + 1, 0).getDate();

function startOf(u: UsageMonth, now: Date): Date {
  if (u.cycleStart) {
    const [y, m, d] = u.cycleStart.split('-').map(Number);
    return new Date(y, m - 1, d);
  }
  return new Date(now.getFullYear(), now.getMonth(), 1);
}

export function usageView(u: UsageMonth, nowMs = Date.now()): UsageView {
  const now = new Date(nowMs);
  const start = startOf(u, now);
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const elapsed = Math.round((today.getTime() - start.getTime()) / DAY) + 1;
  // 下一期从下个月同一重置日开始（那个月没有这一天就取月底）
  const ny = start.getMonth() === 11 ? start.getFullYear() + 1 : start.getFullYear(), nm = (start.getMonth() + 1) % 12;
  const next = new Date(ny, nm, Math.min(u.resetDay, dim(ny, nm)));
  const length = Math.round((next.getTime() - start.getTime()) / DAY);
  const used = u.cycleUsed ?? u.daily.reduce((a, b) => a + b, 0);
  const forecast = elapsed > 0 ? Math.round((used / elapsed) * length) : used;
  const end = new Date(next.getTime() - DAY);
  return {
    used, elapsed, length, forecast,
    over: u.quota > 0 && forecast > u.quota,
    pct: u.quota > 0 ? (used / u.quota) * 100 : null,
    endLabel: `${end.getMonth() + 1} 月 ${end.getDate()} 日`,
  };
}
