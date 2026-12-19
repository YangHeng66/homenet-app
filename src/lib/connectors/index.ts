/*
 * 按一套配置创建真实连接器。没填的模块为 undefined，界面整块隐藏。
 * 演示模式（profile.demo）由调用方改用 src/lib/mock，这里不处理。
 */
import type { Connectors, Endpoint, Profile } from '../types';
import { withFailover, type Remote } from './failover';
import { createHttp, type Http } from './http';
import { createMihomo, type MihomoOptions } from './mihomo';
import { createOpenWrt, type OpenWrtOptions } from './openwrt';
import { createPlugin } from './plugin';
import { createUfi, type UfiOptions } from './ufi';

export interface ConnectorOptions {
  http?: Http;
  /** 用户确认过“允许公网地址”（明文 HTTP，密码会被看到）时为 true */
  allowPublic?: boolean;
  mihomo?: MihomoOptions;
  openwrt?: OpenWrtOptions;
  ufi?: UfiOptions;
}

export const GATEWAY_HEADER = 'X-HomeNet-Key';

/** 远程通道优先于 Tailscale 地址。没有密钥、或者不是 https 时不用它：密码会跟着请求一起发出去 */
export function remoteOf(profile: Profile, m: 'router' | 'mihomo' | 'ufi'): Remote | string | undefined {
  const g = profile.gateway;
  if (g?.secret && g.url.startsWith('https://'))
    return { url: `${g.url.replace(/\/+$/, '')}/${m}`, headers: { [GATEWAY_HEADER]: g.secret }, allowPublic: true };
  return profile[m]?.remoteUrl;
}

export function createConnectors(profile: Profile, opts: ConnectorOptions = {}): Connectors {
  const http = opts.http ?? createHttp({ allowPublic: opts.allowPublic });
  // 每个模块各自判断走局域网地址还是备用地址
  const fo = (k: 'router' | 'mihomo' | 'ufi') => { const e: Endpoint | undefined = profile[k]; return e ? withFailover(http, e.url, remoteOf(profile, k)) : undefined; };
  const r = fo('router'), m = fo('mihomo'), u = fo('ufi');
  const router = profile.router && createOpenWrt(profile.router, r!.http, opts.openwrt);
  return {
    profile,
    router,
    // 插件和路由器共用 rpcd 会话；装没装要等 info() 的结果，store 里探测
    plugin: router && createPlugin((o, mth, a) => router.ubus(o, mth, a)),
    mihomo: profile.mihomo && createMihomo(profile.mihomo, m!.http, opts.mihomo),
    ufi: profile.ufi && createUfi(profile.ufi, u!.http, opts.ufi),
    via() {
      const out: ReturnType<NonNullable<Connectors['via']>> = {};
      if (r && remoteOf(profile, 'router')) out.router = r.via();
      if (m && remoteOf(profile, 'mihomo')) out.mihomo = m.via();
      if (u && remoteOf(profile, 'ufi')) out.ufi = u.via();
      return out;
    },
  };
}

export { addressScope, createHttp } from './http';
export { createMihomo } from './mihomo';
export { createOpenWrt } from './openwrt';
export { createPlugin } from './plugin';
export { createUfi } from './ufi';
