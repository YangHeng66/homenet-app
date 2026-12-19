<script lang="ts">
  /* nikki 的订阅：看用量、更新、切换、换地址、添加。需要路由器插件的 subs 功能。 */
  import { store as s } from '../../lib/store.svelte';
  import { deleteSub, resumeSubJob, useSub } from '../../lib/actions';
  import { subUrlError } from '../../lib/validate';
  import type { SubItem, SubStage } from '../../lib/types';
  import { ago } from '../../lib/format';
  import Icon from './Icon.svelte';
  import { onMount } from 'svelte';

  const STAGE: Record<SubStage, string> = { download: '正在下载订阅', check: '正在校验配置', restart: '正在重启代理，确认节点能用', rollback: '节点连不上，正在退回原来的订阅', done: '完成' };
  /** null 没在编辑；'' 添加新订阅；其他是要换地址的订阅 id */
  let editing = $state<string | null>(null);
  let name = $state('');
  let url = $state('');
  let open = $state('');

  const list = $derived(s.subs?.list ?? []);
  const job = $derived(s.subs?.job);
  const busy = $derived(!!job?.running);
  const urlErr = $derived(url.trim() ? subUrlError(url) : '');
  const ready = $derived(!!url.trim() && !urlErr);

  onMount(resumeSubJob);

  function edit(x?: SubItem) { editing = x?.id ?? ''; name = x?.name ?? ''; url = ''; }
  async function save() {
    const old = list.find(x => x.id === editing);
    if (!ready) return;
    const nm = name.trim() || old?.name || new URL(url.trim()).hostname.slice(0, 24);
    const p = { ...(old ? { id: old.id } : {}), name: nm, url: url.trim() };
    if (await useSub(p, old ? `「${old.name}」换成新地址` : `添加「${nm}」并切过去`)) { editing = null; url = ''; }
  }
  const usage = (x: SubItem) => [x.used && x.total ? `${x.used} / ${x.total}` : x.used, x.expire && `${x.expire.slice(0, 10)} 到期`].filter(Boolean).join(' · ');
</script>

<section class="card">
  <div class="ghead">
    <div class="t"><b>订阅</b><small>{list.length} 个 · 先校验再切换，节点不通会自动退回</small></div>
    <button class="btn sm pri" disabled={busy} onclick={() => edit()}>添加</button>
  </div>

  {#if job && (job.running || job.err)}
    <div class="job" class:bad={!job.running} role="status">
      <i></i><span><b>{job.running ? STAGE[job.stage] : '上次没换成'}</b><small>{job.running ? `${job.name ?? ''}${job.stage === 'restart' ? ' · 这十几秒 App 可能连不上，会自动恢复' : ''}` : job.err}</small></span>
    </div>
  {/if}
  {#if s.subs?.file}<p class="hint2 note"><Icon name="info" /><span>nikki 现在用的是本地配置文件 {s.subs.file}，切到下面任意一个订阅后改用订阅。</span></p>{/if}

  <ul class="sl">
    {#each list as x (x.id)}
      <li class:on={x.active}>
        <button class="row" onclick={() => (open = open === x.id ? '' : x.id)} aria-expanded={open === x.id}>
          <b>{x.name}</b>{#if x.active}<em class="tag me">使用中</em>{/if}
          <small>{x.maskedUrl}</small>
          <small>{x.updatedAt ? `${ago(x.updatedAt)}更新` : '还没下载过'}{usage(x) ? ' · ' + usage(x) : ''}</small>
        </button>
        {#if x.active || open === x.id}
          <div class="acts">
            <button class="btn sm" disabled={busy} onclick={() => useSub({ id: x.id }, x.active ? `更新「${x.name}」` : `切换到「${x.name}」`)}>{x.active ? '更新' : '切换到它'}</button>
            <button class="btn sm" disabled={busy} onclick={() => edit(x)}>换地址</button>
            {#if !x.active}<button class="btn sm danger" disabled={busy} onclick={() => deleteSub(x.id, x.name)}>删除</button>{/if}
          </div>
        {/if}
      </li>
    {:else}
      <li class="empty">还没有订阅。点“添加”粘贴 Clash 订阅地址。</li>
    {/each}
  </ul>

  {#if editing !== null}
    <form class="qedit form" onsubmit={e => { e.preventDefault(); save(); }}>
      <label class="wide"><input bind:value={name} placeholder="名字，比如 家宽" maxlength="24" autocomplete="off" aria-label="订阅名字" /></label>
      <label class="wide"><input bind:value={url} placeholder="https://…/clash.yaml" maxlength="600" inputmode="url" autocomplete="off" autocapitalize="off" spellcheck="false" aria-label="订阅地址" aria-invalid={!!urlErr} /></label>
      <small>{urlErr || '填 Clash / mihomo 格式的订阅地址。地址只发给你的路由器，App 里不保存。'}</small>
      <div class="actions" style="margin-top:4px"><button class="btn" type="button" onclick={() => (editing = null)}>取消</button><button class="btn pri" type="submit" disabled={!ready || busy}>{editing ? '换成这个地址' : '添加并切换'}</button></div>
    </form>
  {/if}
</section>

<style>
  .sl { list-style: none; margin: 0; padding: 0 16px 14px; display: grid; gap: 8px; }
  .sl li { border: 1.5px solid var(--line); border-radius: 14px; background: var(--s2); }
  .sl li.on { border-color: var(--lime); }
  .sl li.empty { padding: 12px; font-size: 13px; color: var(--ink-3); }
  .row { all: unset; box-sizing: border-box; width: 100%; padding: 11px 12px; display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 3px 8px; align-items: center; cursor: pointer; }
  .row:focus-visible { outline: 2px solid var(--lime); outline-offset: 2px; border-radius: 14px; }
  .row b { font-size: 14px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .row small { grid-column: 1 / -1; font: 500 11px var(--mono); color: var(--ink-3); overflow-wrap: anywhere; }
  .acts { display: flex; gap: 8px; padding: 0 12px 12px; }
  .form { margin: 0; padding: 2px 16px 16px; }
  .note { margin: 0 16px 12px; }
  .job { display: grid; grid-template-columns: 22px minmax(0, 1fr); gap: 10px; align-items: center; margin: 0 16px 12px; padding: 11px 12px; border-radius: 14px; background: var(--s2); }
  .job i { width: 18px; height: 18px; border-radius: 50%; border: 2.5px solid var(--s3); border-top-color: var(--lime); animation: spin .9s linear infinite; }
  .job.bad { background: var(--mx-coral-10); }
  .job.bad i { animation: none; border: 0; background: var(--coral); }
  .job b { display: block; font-size: 13px; }
  .job small { display: block; margin-top: 2px; font-size: 12px; line-height: 1.5; color: var(--ink-2); overflow-wrap: anywhere; }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .job i { animation: none; } }
</style>
