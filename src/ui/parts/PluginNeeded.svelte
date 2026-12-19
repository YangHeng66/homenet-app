<script lang="ts">
  /* 路由器上没装 HomeNet 插件时，进阶功能的位置显示这张卡：说明要装什么、怎么装、装完重新检测。 */
  import { conn, probePlugin, store as s } from '../../lib/store.svelte';
  import { toast } from '../../lib/ui.svelte';
  import { PLUGIN_VERSION } from '../../lib/plugin-info';
  import Icon from './Icon.svelte';

  let { what, onfound }: { what: string; onfound?: () => void } = $props();
  let open = $state(false);
  let checking = $state(false);

  const host = $derived.by(() => {
    try { return new URL(conn.profile.router?.url ?? '').hostname || '路由器地址'; } catch { return '路由器地址'; }
  });
  const pkg = `homectl-${PLUGIN_VERSION}.tar.gz`;
  const cmds = $derived([
    `scp ${pkg} root@${host}:/tmp/`,
    `ssh root@${host}`,
    `cd /tmp && tar xzf ${pkg} && sh homectl-${PLUGIN_VERSION}/install.sh`,
  ]);

  async function copy() {
    try { await navigator.clipboard.writeText(cmds.join('\n')); toast('已复制命令'); } catch { toast('复制失败，请长按命令手动复制'); }
  }

  async function recheck() {
    checking = true;
    try {
      await probePlugin();
      if (s.pluginState === 'ok') { toast(`已检测到插件 ${s.pluginInfo?.version}`); onfound?.(); }
      else toast(s.pluginState === 'missing' ? '还是没检测到插件' : '连不上路由器，稍后再试');
    } finally { checking = false; }
  }
</script>

<style>
  .need { margin-top: 12px; border: 1.5px dashed var(--line-2); border-radius: 14px; padding: 12px; }
  .need .t { display: flex; gap: 8px; align-items: flex-start; font-size: 13px; line-height: 1.5; color: var(--ink-2); }
  .need .t :global(svg) { flex: none; width: 16px; height: 16px; margin-top: 2px; color: var(--lime-t); }
  .need .t b { color: var(--ink); font-weight: 600; }
  .row { display: flex; gap: 8px; margin-top: 10px; flex-wrap: wrap; }
  ol { margin: 10px 0 0; padding-left: 18px; font-size: 12px; line-height: 1.6; color: var(--ink-3); }
  ol li { margin-top: 6px; }
  pre { margin: 6px 0 0; padding: 8px 10px; border-radius: 10px; background: var(--s2); color: var(--ink); font: 500 11px/1.6 var(--mono); white-space: pre-wrap; word-break: break-all; user-select: text; }
</style>

<div class="need">
  <p class="t"><Icon name="plug" /><span><b>需要在路由器上安装 HomeNet 插件</b><br />{what}要靠路由器上的插件来做，手机关了也照常生效。安装只新增文件，不改代理、防火墙和 Wi-Fi 的现有设置，可以随时卸载。</span></p>
  <div class="row">
    <button class="btn sm" onclick={() => (open = !open)} aria-expanded={open}>{open ? '收起' : '怎么安装'}</button>
    <button class="btn sm" onclick={recheck} disabled={checking}>{checking ? '检测中' : '重新检测'}</button>
  </div>
  {#if open}
    <ol>
      <li>在电脑上拿到插件包 <span class="mono">{pkg}</span>（HomeNet 发布页或源码仓库的 router-plugin）。要求 OpenWrt 23.05 以上、装了 LuCI。</li>
      <li>在电脑终端里执行（密码是路由器的 root 密码）：<pre>{cmds.join('\n')}</pre><button class="btn sm" style="margin-top:6px" onclick={copy}>复制命令</button></li>
      <li>看到“完成”后回到这里点“重新检测”。</li>
      <li>卸载：<span class="mono">sh /usr/libexec/homectl/uninstall.sh</span>，会删掉插件建的防火墙表和定时任务。</li>
    </ol>
  {/if}
</div>
