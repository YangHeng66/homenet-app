/* 界面输入的整理和校验（设置向导、改名） */
import { normalizeHost } from './rules';

/** DHCP 主机名：字母数字和连字符，首尾不能是连字符，最长 63 */
export const isHostname = (v: string) => /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/.test(v);

/** 路由器插件的设备备注：1–24 个字符（按码点数），不能有控制字符、引号、反斜杠，前后不能有空格 */
export const isNote = (v: string) => {
  const n = [...v].length;
  return n >= 1 && n <= 24 && v.trim() === v && !/[\u0000-\u001f\u007f"'`\\]/.test(v);
};

/** 用户只填 IP 时补上 http:// 和默认端口，去掉结尾的 /；填不成合法地址返回 null */
export function normalizeUrl(raw: string, defaultPort?: number): string | null {
  let t = raw.trim();
  if (!t || /\s/.test(t)) return null;
  if (!/^[a-z][a-z0-9+.-]*:\/\//i.test(t)) t = 'http://' + t;
  let u: URL;
  try { u = new URL(t); } catch { return null; }
  if ((u.protocol !== 'http:' && u.protocol !== 'https:') || !u.hostname) return null;
  if (defaultPort && !u.port) u.port = String(defaultPort);
  return u.toString().replace(/\/$/, '');
}

/** 订阅地址的问题，没问题返回空串。规则和插件的 sub_url_ok 一致 */
export function subUrlError(raw: string): string {
  const t = raw.trim();
  if (!/^https?:\/\//i.test(t)) return '要以 http:// 或 https:// 开头';
  if (/[\s"'`\\]/.test(t) || t.length > 600) return '地址里有空格或引号，或者太长';
  try { return new URL(t).pathname === '/' && !new URL(t).search ? '地址不完整，后面还有路径' : ''; } catch { return '地址格式不对'; }
}

export function parseDomains(raw: string): string[] {
  return [...new Set(raw.split(/[\s,，]+/).map(normalizeHost).filter(Boolean))];
}
