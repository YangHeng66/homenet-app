<script lang="ts">
  import { onMount } from 'svelte';
  import { flip } from 'svelte/animate';
  import { store as s, conn, go, serviceName, moduleError, refreshSpeed, refreshRouter, refreshUfi, refreshConns, refreshWifi, refreshClients, refreshReach, refreshSubs, loadF50, keyLine, settings, saveSettings } from '../../lib/store.svelte';
  import { poll } from '../../lib/poll';
  import { toast, openSheet, ui } from '../../lib/ui.svelte';
  import { CARD_NAME, HOME_CARDS, mergeOrder, type HomeCard } from '../../lib/layout';
  import { Reorder } from '../reorder.svelte';
  import { applyScene, toggleRouterWifi, toggleF50Wifi, toggleData, toggleNikki, speedTest, updateAllSubs, resetWan, rebootF50 } from '../../lib/actions';
  import { ago, gb, mbs, latClass } from '../../lib/format';
  import type { IconName } from '../../lib/icons';
  import type { UfiSignal } from '../../lib/types';

  const sigCap = (g: UfiSignal) => g.sinr == null && g.rsrq == null
    ? `RSRP −${Math.abs(g.rsrp)} dBm`
    : `SINR ${g.sinr ?? '—'} · RSRQ ${g.rsrq != null ? `−${Math.abs(g.rsrq)}` : '—'}`;
  import Icon from '../parts/Icon.svelte';
  import Topo from '../parts/Topo.svelte';
  import KeyLineCard from '../parts/KeyLineCard.svelte';
  import SpeedCard from '../parts/SpeedCard.svelte';
  import { clientColor, initials } from '../devices/client';
  import ModuleError from '../parts/ModuleError.svelte';

  onMount(() => {
    refreshWifi(); refreshClients(); loadF50();
    if (conn.mihomo && !s.providers.length) conn.mihomo.getProviders().then(p => (s.providers = p), () => {});
    if (Date.now() - s.reachAt > 60_000) refreshReach();
    return poll(() => Promise.all([refreshSpeed(), refreshRouter(), refreshUfi(), refreshConns()]));
  });

  // 插件能力探测完才知道有没有订阅功能
  $effect(() => { if (s.has('subs') && !s.subs) refreshSubs().catch(() => {}); });
  // 套餐总量在插件里，不读的话流量圆环没有分母
  $effect(() => { if (conn.plugin && s.has('usage') && !s.usage) conn.plugin.usage().then(u => (s.usage = u), () => {}); });
  const subAt = $derived(s.subs?.list.find(x => x.active)?.updatedAt);

  let busy = $state<Record<string, boolean>>({});
  let editScenes = $state(false);
  let lastSpeed = $state('');
  async function act(k: string, fn: () => Promise<unknown>) {
    busy[k] = true;
    try { await fn(); } finally { busy[k] = false; }
  }

  interface Tile { k: string; name: string; sub: string; ic: IconName; on?: boolean; hz?: boolean; na?: boolean; run: () => void }
  const mods = (['router', 'mihomo', 'ufi'] as const).filter(m => conn[m]);
  const speedNa = conn.ufi?.limits?.speedTest;
  const failed = $derived(mods.filter(m => moduleError(m)));
  const radio5 = $derived(s.radios.find(r => r.band === '5g'));
  const tiles = $derived.by(() => {
    const t: Tile[] = [];
    if (radio5) t.push({ k: 'w5', name: '路由 Wi-Fi', sub: radio5.up ? `5G CH${radio5.channel}` : '已关闭', ic: 'wifi', on: radio5.up, run: () => toggleRouterWifi(radio5.id) });
    if (s.ufiWifi) t.push({ k: 'fw', name: 'F50 Wi-Fi', sub: s.ufiWifi.on ? s.ufiWifi.ssid : '已关闭', ic: 'wifi', on: s.ufiWifi.on, run: toggleF50Wifi });
    if (s.ufi) t.push({ k: 'data', name: '移动数据', sub: s.ufi.dataOn ? s.ufi.pdp.replace('IPv4v6', 'IPv4+v6') : '已关闭', ic: 'cell', on: s.ufi.dataOn, run: toggleData });
    if (conn.mihomo && serviceName()) t.push({ k: 'nikki', name: serviceName()!, sub: s.nikkiRunning ? ({ rule: '规则模式', global: '全局模式', direct: '直连模式' })[s.mode] : '已停止', ic: 'shield', on: s.nikkiRunning, run: toggleNikki });
    if (conn.ufi) t.push({ k: 'speed', name: '测速', sub: speedNa ? '暂不支持' : lastSpeed || '带宽测试', ic: 'gauge', na: !!speedNa, run: () => (speedNa ? speedTest() : act('speed', async () => { await speedTest(); lastSpeed = '刚刚测过'; })) });
    if (conn.mihomo) t.push({ k: 'sub', name: '更新订阅', sub: s.providers.length ? ago(Math.max(...s.providers.map(p => p.updatedAt))) : subAt ? ago(subAt) : '—', ic: 'sync', run: () => act('sub', updateAllSubs) });
    if (conn.router) t.push({ k: 'wan', name: '重置 WAN', sub: s.status?.wan.device ?? 'WAN', ic: 'plug', hz: true, run: resetWan });
    if (conn.ufi) t.push({ k: 'f50', name: '重启 F50', sub: '约 60 秒', ic: 'power', hz: true, run: rebootF50 });
    return t;
  });

  const temp = $derived(s.ufi?.temps.board ?? 0);
  const throttle = $derived(s.ufi?.temps.throttleAt ?? 60);
  const quota = $derived(s.usage?.quota || 0);
  const month = $derived(s.ufi?.monthBytes ?? s.usage?.cycleUsed ?? s.usage?.daily.reduce((a, b) => a + b, 0) ?? 0);
  const online = $derived(s.clients.filter(c => c.online));
  // 没有插件时路由器给不出单设备速率，改为显示无线 / 有线台数
  const linkSummary = $derived.by(() => {
    const wifi = online.filter(c => c.link !== 'wired').length;
    return [wifi && `无线 ${wifi}`, online.length - wifi && `有线 ${online.length - wifi}`].filter(Boolean).join(' · ');
  });
  const fastest = $derived(online.length ? online.reduce((a, b) => (b.rate.down > a.rate.down ? b : a)) : null);
  /* ── 卡片顺序 ── */
  const ro = new Reorder(mergeOrder(settings.homeOrder), () => ui.homeEdit, () => { ui.homeEdit = true; editScenes = false; }, saveOrder);
  function saveOrder(order: HomeCard[]) { settings.homeOrder = [...order]; saveSettings(); }
  function resetOrder() { ro.order = [...HOME_CARDS]; settings.homeOrder = []; saveSettings(); toast('已恢复默认顺序'); }
  onMount(() => () => { ui.homeEdit = false; });
  const isDefault = $derived(ro.order.every((k, i) => k === HOME_CARDS[i]));
  const SIZE: Record<HomeCard, 'f' | 'm' | 's'> = { topo: 'f', scenes: 'f', keyline: 'm', speed: 'm', signal: 's', temp: 's', usage: 's', clients: 's', reach: 'f', controls: 'f' };
  const shown = $derived(ro.order.filter(k => {
    if (k === 'scenes') return s.scenes.length > 0 || s.has('scenes');
    if (k === 'keyline') return !!s.proxies?.groups.some(g => g.name === keyLine.group);
    if (k === 'signal' || k === 'temp') return !!s.ufi;
    if (k === 'reach') return !!conn.mihomo;
    return true;
  }));
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches || settings.saver;

  const reachAgo = $derived(s.reachAt ? ago(s.reachAt) : '');
</script>

<main class="page home" class:editing={ui.homeEdit} {@attach ro.attach}>
  {#if ui.homeEdit}
    <div class="lbar">
      <span>按住卡片拖动排序</span>
      <button class="btn sm" disabled={isDefault} onclick={resetOrder}>恢复默认</button>
      <button class="btn sm pri" onclick={() => (ui.homeEdit = false)}>完成</button>
    </div>
  {/if}
  {#if failed.length}
    <div class="errs">{#each failed as m, i (m)}<ModuleError module={m} compact={i > 0} />{/each}</div>
  {/if}
  {#each shown as k (k)}
    <div class="hm {SIZE[k]}" class:lifted={ro.dragging === k} data-k={k} animate:flip={{ duration: still ? 0 : 200 }}>
      {#if k === 'topo'}
        <Topo />
      {:else if k === 'scenes'}
        {#if !s.scenes.length}
          <button class="card newscene" onclick={() => openSheet({ kind: 'scene' })}><span class="ic"><Icon name="plus" /></span><span><b>新建场景</b><small>一键切换代理模式、分组和 Wi-Fi</small></span></button>
        {:else}
        <div class="h2"><h2>场景</h2>{#if s.has('scenes')}<button onclick={() => (editScenes = !editScenes)}>{editScenes ? '完成' : '编辑'}</button>{/if}</div>
        <div class="scenes" class:editing={editScenes}>
          {#each s.scenes as sc (sc.id)}
            <button class="scene" class:on={sc.id === s.activeScene && !editScenes} class:hz={sc.hazard} onclick={() => (editScenes ? openSheet({ kind: 'scene', id: sc.id }) : applyScene(sc.id))}>
              <span class="ic"><Icon name={editScenes ? 'edit' : sc.icon} /></span>
              <span><b>{sc.name}</b><small>{sc.desc.split('\n')[0]}<br />{sc.desc.split('\n')[1] ?? ''}</small></span>
            </button>
          {/each}
          {#if editScenes}
            <button class="scene add" onclick={() => openSheet({ kind: 'scene' })}><span class="ic"><Icon name="plus" /></span><span><b>新建场景</b><small>一键切换代理模式、<br />分组、Wi-Fi、暂停设备</small></span></button>
          {/if}
        </div>
        {/if}
      {:else if k === 'keyline'}
        <KeyLineCard />
      {:else if k === 'speed'}
        <SpeedCard />
      {:else if k === 'signal'}
        {#if s.ufi}
          <button class="card tile" onclick={() => go('dev')}>
            <div class="lbl">{s.ufi.signal.network.startsWith('4G') ? '4G' : '5G'} 信号</div>
            <div class="bars4">{#each [30, 55, 80, 100] as h, i (h)}<i class:on={i < s.ufi.signal.bars} style="height:{h}%"></i>{/each}</div>
            <div class="val disp">{s.ufi.signal.bands[0] ?? '—'}</div>
            <div class="cap mono">{sigCap(s.ufi.signal)}</div>
          </button>
        {/if}
      {:else if k === 'temp'}
        <button class="card tile" onclick={() => go('dev')}>
          <div class="lbl">F50 温度</div>
          <svg class="gauge" viewBox="0 0 120 70" aria-hidden="true">
            <defs><linearGradient id="tg" x1="0" x2="1"><stop offset="0" stop-color="var(--mint)" /><stop offset=".6" stop-color="var(--lime)" /><stop offset="1" stop-color="var(--coral)" /></linearGradient></defs>
            <path d="M12 62a48 48 0 0 1 96 0" fill="none" stroke="var(--s3)" stroke-width="9" stroke-linecap="round" />
            <path d="M12 62a48 48 0 0 1 96 0" fill="none" stroke="url(#tg)" stroke-width="9" stroke-linecap="round" stroke-dasharray="150.8" stroke-dashoffset={150.8 * (1 - Math.min(100, temp) / 100)} />
            <text x="60" y="58" text-anchor="middle" font-family="Bricolage Grotesque" font-weight="800" font-size="24" fill="var(--ink)">{temp}°</text>
          </svg>
          <div class="cap mono" style="text-align:center">{temp < throttle ? `离限速 ${Math.round((throttle - temp) * 10) / 10}°` : '已在限速'}</div>
        </button>
      {:else if k === 'usage'}
        <button class="card tile" onclick={() => go(s.ufi ? 'dev' : 'more')}>
          <div class="lbl">本月流量</div>
          <div class="row-ring">
            <svg class="ring" viewBox="0 0 64 64"><circle cx="32" cy="32" r="26" fill="none" stroke="var(--s3)" stroke-width="8" /><circle cx="32" cy="32" r="26" fill="none" stroke="var(--sky)" stroke-width="8" stroke-linecap="round" stroke-dasharray="163.4" stroke-dashoffset={163.4 * (1 - (quota ? Math.min(1, month / quota) : 0))} transform="rotate(-90 32 32)" />{#if quota}<text x="32" y="36.5" text-anchor="middle" font-family="Geist Mono" font-weight="600" font-size="13" fill="var(--ink-2)">{Math.round((month / quota) * 100)}%</text>{/if}</svg>
            <div><div class="val disp" style="font-size:24px">{gb(month, month >= 100 * 1024 ** 3 ? 0 : 1)}<u>GB</u></div><div class="cap mono">今日 {gb(s.ufi?.todayBytes ?? s.usage?.daily.at(-1) ?? 0, 1)}G</div></div>
          </div>
        </button>
      {:else if k === 'clients'}
        <button class="card tile" onclick={() => go('dev')}>
          <div class="lbl">在线设备</div>
          <div class="avatars">{#each online.slice(0, 4) as c (c.mac)}<span style="background:{clientColor(c)}">{initials(c.name)}</span>{/each}</div>
          <div class="val disp">{online.length}<u>台</u></div>
          <div class="cap mono">{fastest && fastest.rate.down > 100 * 1024 ? `最快 ${fastest.name} ↓${mbs(fastest.rate.down)}MB/s` : online.length ? linkSummary : '—'}</div>
        </button>
      {:else if k === 'reach'}
        <section class="card tile">
          <div class="lbl">连通性 · 线路延迟<span class="r mono dim">{reachAgo}</span></div>
          <ul class="reach">
            {#each s.reach as r (r.name)}
              <li><i class={r.delay == null ? 'x' : r.delay < 200 ? '' : r.delay < 320 ? 'w' : 'x'}></i><span>{r.name} <span class="dim mono" style="font-size:11px" title={r.guessed ? '按规则名推测的分组，看到这个网站的实时连接后会以实际为准' : undefined}>{r.via}{r.guessed ? ' · 推测' : ''}</span></span><b class={latClass(r.delay)}>{r.delay == null ? '超时' : r.delay + 'ms'}</b></li>
            {/each}
          </ul>
        </section>
      {:else if k === 'controls'}
        <div class="h2"><h2>快捷控制</h2>{#if s.has('tasks')}<button onclick={() => go('more')}>定时任务</button>{/if}</div>
        <div class="cc">
          {#each tiles as t (t.k)}
            <button class="tg" class:on={t.on} class:hz={t.hz} class:na={t.na} class:busy={busy[t.k]} onclick={t.run}><Icon name={t.ic} /><span><b>{t.name}</b><small>{t.sub}</small></span></button>
          {/each}
        </div>
      {/if}
      {#if ui.homeEdit}
        <button class="grip" aria-label="移动{CARD_NAME[k]}，方向键调整" onkeydown={e => { const d = /Up|Left/.test(e.key) ? -1 : /Down|Right/.test(e.key) ? 1 : 0; if (d) { e.preventDefault(); ro.nudge(k, shown, d); } }}>
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M5 9h14M5 15h14" /></svg>
        </button>
      {/if}
    </div>
  {/each}
  {#if !ui.homeEdit}<button class="btn layout" onclick={() => { ui.homeEdit = true; editScenes = false; scrollTo({ top: 0 }); }}>调整布局</button>{/if}
</main>
