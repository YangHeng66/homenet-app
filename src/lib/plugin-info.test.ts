import { readFileSync } from 'node:fs';
import { expect, it } from 'vitest';
import { PLUGIN_VERSION } from './plugin-info';

it('App 里写的插件版本和 router-plugin 的 VERSION、core.uc 一致', () => {
  const ver = readFileSync('router-plugin/VERSION', 'utf8').trim();
  const core = readFileSync('router-plugin/files/usr/share/ucode/homectl/core.uc', 'utf8');
  expect(PLUGIN_VERSION).toBe(ver);
  expect(core).toContain(`const VERSION = '${ver}';`);
});
