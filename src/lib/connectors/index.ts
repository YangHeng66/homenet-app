/*
 * 按一套配置创建真实连接器。没填的模块为 undefined，界面整块隐藏。
 * 演示模式（profile.demo）由调用方改用 src/lib/mock，这里不处理。
 */
import type { Connectors, Endpoint, Profile } from '../types';
import { withFailover } from './failover';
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

export function createConnectors(profile: Profile, opts: ConnectorOptions = {}): Connectors {
  const http = opts.http ?? createHttp({ allowPublic: opts.allowPublic });
  // 每个模块各自判断走局域网地址还是 Tailscale 备用地址
  const fo = (e?: Endpoint) => (e ? withFailover(http, e.url, e.remoteUrl) : undefined);
  const r = fo(profile.router), m = fo(profile.mihomo), u = fo(profile.ufi);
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
      if (profile.router?.remoteUrl) out.router = r!.via();
      if (profile.mihomo?.remoteUrl) out.mihomo = m!.via();
      if (profile.ufi?.remoteUrl) out.ufi = u!.via();
      return out;
    },
  };
}

export { addressScope, createHttp } from './http';
export { createMihomo } from './mihomo';
export { createOpenWrt } from './openwrt';
export { createPlugin } from './plugin';
export { createUfi } from './ufi';
