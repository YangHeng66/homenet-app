<script lang="ts">
  import { ui } from '../lib/ui.svelte';
  import { dockKeep, dockRevert } from '../lib/txn.svelte';
  const C = 150.8;
  const d = $derived(ui.dock!);
  const pending = $derived(d.phase === 'pending');
  const offset = $derived(pending ? C * (1 - d.left / d.secs) : 0);
</script>

<section class="dock" class:ok={d.phase === 'ok'} class:fail={d.phase === 'fail'} style="margin-bottom:12px" role="status">
  <div class="rg">
    <svg viewBox="0 0 56 56"><circle class="tr" cx="28" cy="28" r="24" /><circle class="pg" cx="28" cy="28" r="24" stroke-dasharray={C} stroke-dashoffset={offset} /></svg>
    <output>{d.phase === 'ok' ? '✓' : d.phase === 'rb' ? '↺' : d.phase === 'fail' ? '!' : d.left}</output>
  </div>
  <b>{d.title}</b>
  <p>{pending && d.checking ? '正在检测网络，通了会自动保留' : d.sub}</p>
  {#if pending && d.note}<p class="note">{d.note}</p>{/if}
  {#if pending && (d.canRevert || d.canKeep)}
    <div class="acts">
      {#if d.canRevert}<button class="btn" onclick={() => dockRevert()}>立即恢复</button>{/if}
      {#if d.canKeep}<button class="btn pri" onclick={() => dockKeep()}>保留更改</button>{/if}
    </div>
  {/if}
</section>
