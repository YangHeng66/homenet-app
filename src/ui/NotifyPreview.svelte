<script lang="ts">
  /* 浏览器里没有系统通知：在右上角模拟安卓通知的内容和按钮，按钮和原生通知走同一条路 */
  import { onDestroy } from 'svelte';
  import { preview } from '../lib/notify.svelte';
  import { dockKeep, dockRevert } from '../lib/txn.svelte';

  let now = $state(Date.now());
  const t = setInterval(() => (now = Date.now()), 1000);
  onDestroy(() => clearInterval(t));

  const p = $derived(preview.pending);
  const left = $derived(p ? Math.max(0, Math.ceil((p.deadline - now) / 1000)) : 0);
  const mmss = (n: number) => `${Math.floor(n / 60)}:${String(n % 60).padStart(2, '0')}`;
</script>

{#if p || preview.items.length}
  <div class="npv" aria-label="通知预览">
    <small class="npv-tag">通知预览 · 浏览器里模拟安卓系统通知</small>
    {#if p}
      <article class="npv-n ongoing">
        <header><i></i>HomeNet · 待确认的改动<time class="mono">{mmss(left)}</time></header>
        <b>{p.title}</b>
        <p>{p.body}</p>
        {#if p.canKeep || p.canRevert}
          <footer>
            {#if p.canKeep}<button onclick={() => dockKeep()}>保留</button>{/if}
            {#if p.canRevert}<button onclick={() => dockRevert()}>撤销</button>{/if}
          </footer>
        {/if}
      </article>
    {/if}
    {#each preview.items as it (it.id)}
      <article class="npv-n">
        <header><i></i>HomeNet<time class="mono">刚刚</time></header>
        <b>{it.title}</b>
        <p>{it.body}</p>
      </article>
    {/each}
  </div>
{/if}

<style>
  .npv { position: fixed; top: calc(8px + env(safe-area-inset-top)); right: 8px; z-index: 90; width: min(340px, calc(100vw - 16px)); display: grid; gap: 6px; pointer-events: none; }
  .npv-tag { justify-self: end; font-size: 10px; color: var(--ink-3); background: var(--s2); padding: 2px 8px; border-radius: 999px; }
  .npv-n { pointer-events: auto; background: var(--s1); border: 1px solid var(--s3); border-radius: 18px; padding: 10px 14px 12px; box-shadow: 0 10px 30px rgba(0, 0, 0, .35); animation: npv-in .25s both; }
  .npv-n.ongoing { border-color: var(--mx-amber-40); }
  .npv-n header { display: flex; align-items: center; gap: 6px; font-size: 11px; color: var(--ink-3); }
  .npv-n header i { width: 14px; height: 14px; border-radius: 50%; background: var(--lime); }
  .npv-n header time { margin-left: auto; }
  .npv-n.ongoing header time { color: var(--amber); font-weight: 700; }
  .npv-n b { display: block; margin-top: 6px; font-size: 13.5px; }
  .npv-n p { margin: 2px 0 0; font-size: 12px; color: var(--ink-2); line-height: 1.4; }
  .npv-n footer { display: flex; gap: 18px; margin-top: 8px; }
  .npv-n footer button { background: none; border: 0; padding: 4px 0; color: var(--lime-t); font: 700 12.5px var(--body, inherit); cursor: pointer; }
  @keyframes npv-in { from { opacity: 0; transform: translateY(-8px); } }
</style>
