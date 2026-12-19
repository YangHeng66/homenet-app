/* 没设重点线路时的默认值：订阅里名字带 AI 的分组。用户在配置里选过的优先。 */
import type { KeyLine, ProxyGroup } from './types';

const NAMES = [/(^|[^a-z])ai([^a-z]|$)/i, /claude|chatgpt|openai/i];
/** 分流规则都会把 claude.ai 归到 AI 分组；这个路径返回 ip= / loc=，不用登录 */
const CHECK_URL = 'https://claude.ai/cdn-cgi/trace';

export function autoKeyLine(groups: ProxyGroup[]): KeyLine | undefined {
  for (const re of NAMES) {
    const hit = groups.filter(g => re.test(g.name));
    const g = hit.find(x => x.type === 'Selector') ?? hit[0];
    if (g) return { id: 'auto', name: g.name, group: g.name, checkUrl: CHECK_URL, domains: [] };
  }
  return undefined;
}

/** 顺着分组一路找到真正的节点名 */
export function resolveNode(groups: ProxyGroup[], name: string | undefined): string | undefined {
  for (let i = 0; i < 8 && name; i++) {
    const g = groups.find(x => x.name === name);
    if (!g) return name;
    name = g.now;
  }
  return undefined;
}
