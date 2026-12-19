<script lang="ts">
  import { store as s, conn } from '../../lib/store.svelte';
  import { chartPath, rateParts } from '../../lib/format';
  import { toast } from '../../lib/ui.svelte';

  const W = 300, H = 96, MAX = 8, MB = 1048576;
  let range = $state<'live' | 'h' | 'd'>('live');
  /** 插件按分钟记的 WAN 速率（MB/s）；实时模式时为 null */
  let hist = $state.raw<{ down: number[]; up: number[] } | null>(null);
  const sd = $derived(range !== 'live' && hist ? hist.down : s.speedDown);
  const su = $derived(range !== 'live' && hist ? hist.up : s.speedUp);
  // 历史曲线按区间里的最大值缩放，实时沿用固定刻度；只改 path 的 d 属性，点数固定，不重建节点
  const max = $derived(range === 'live' ? MAX : Math.max(0.5, ...sd) * 1.15);
  const d = $derived(sd.length > 1 ? chartPath(sd, W, H, max) : '');
  const u = $derived(su.length > 1 ? chartPath(su.map(v => v * 4), W, H, max) : '');
  const area = $derived(d ? `${d} L${W} ${H} L0 ${H}Z` : '');
  // 历史模式显示区间平均，实时显示最新一点
  const avgOf = (a: number[]) => (a.length ? a.reduce((x, y) => x + y, 0) / a.length : 0);
  const down = $derived(rateParts((range === 'live' ? sd.at(-1) ?? 0 : avgOf(sd)) * MB));
  const up = $derived(rateParts((range === 'live' ? su.at(-1) ?? 0 : avgOf(su)) * MB));
  async function pick(r: typeof range) {
    if (r === 'live') { range = r; hist = null; return; }
    if (!conn.plugin || !s.has('history')) { toast(s.needPlugin ? '历史曲线需要在路由器上安装 HomeNet 插件' : s.limit('history') ?? '历史曲线需要路由器插件'); return; }
    try {
      const h = await conn.plugin.history(r);
      hist = { down: h.down.map(v => v / MB), up: h.up.map(v => v / MB) };
      range = r;
    } catch (e) { toast(e instanceof Error ? e.message : '读不到历史'); }
  }
</script>

<section class="card speed pad">
  <div class="lbl">网速{range === 'live' ? '' : ' · 平均'}<span class="r"><span class="seg-mini">
    <button class:on={range === 'live'} onclick={() => pick('live')}>实时</button>
    <button class:on={range === 'h'} onclick={() => pick('h')}>1 小时</button>
    <button class:on={range === 'd'} onclick={() => pick('d')}>24 小时</button>
  </span></span></div>
  <div class="big">
    <div><b>{down[0]}</b><u>{' '}{down[1]} 下载</u></div>
    <div class="up"><b>{up[0]}</b><u>{' '}{up[1]} 上传</u></div>
  </div>
  <svg viewBox="0 0 {W} {H}" preserveAspectRatio="none" aria-hidden="true">
    <defs><linearGradient id="sg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="var(--lime)" stop-opacity=".35" /><stop offset="1" stop-color="var(--lime)" stop-opacity="0" /></linearGradient></defs>
    <path d={area} fill="url(#sg)" />
    <path d={d} fill="none" stroke="var(--lime)" stroke-width="2" vector-effect="non-scaling-stroke" />
    <path d={u} fill="none" stroke="var(--sky)" stroke-width="1.5" stroke-dasharray="3 3" vector-effect="non-scaling-stroke" />
  </svg>
</section>
