<script lang="ts">
  import { ui, closeSheet, toast, type SheetState } from '../lib/ui.svelte';
  import { store as s, conn } from '../lib/store.svelte';
  import { POLICY, TASK_TEMPLATES, addTaskFromTemplate, saveScene, deleteScene, type TaskTemplate, setClientPolicy, setClientLimit, setClientFixed, setClientBlocked, renameClient, setClientNote } from '../lib/actions';
  import { isHostname, isNote } from '../lib/validate';
  import type { ClientPolicy } from '../lib/types';
  import PluginNeeded from './parts/PluginNeeded.svelte';
  import { REPEATS, parseStep, stepOf, sceneImpact, type Repeat, type Step } from '../lib/sched';
  import type { Scene } from '../lib/types';
  import { mbs, gb } from '../lib/format';
  import Icon from './parts/Icon.svelte';
  import Switch from './parts/Switch.svelte';
  import Chan from './parts/Chan.svelte';
  import { clientColor, clientIcon } from './devices/client';

  let last = $state.raw<SheetState | null>(null);
  $effect(() => { if (ui.sheet) last = ui.sheet; });
  const view = $derived(ui.sheet ?? last);
  const c = $derived(view?.kind === 'client' ? s.clients.find(x => x.mac === view.mac) : undefined);
  const ctl = $derived(c ? s.controls[c.mac] : undefined);
  const LIMITS: [string, string][] = [['0', '不限'], ['50', '50M'], ['10', '10M'], ['2', '2M']];

  /* ── 改名：装了插件写中文备注；没装只能改 DHCP 主机名（合法主机名） ── */
  let renaming = $state(false);
  let newName = $state('');
  let saving = $state(false);
  $effect(() => { if (!ui.sheet) renaming = false; });
  const noteMode = $derived(s.has('client-note'));
  const nameOk = $derived(noteMode ? !newName.trim() || isNote(newName.trim()) : isHostname(newName.trim()));
  function startRename() {
    if (!c) return;
    newName = noteMode ? (ctl?.note ?? '') : isHostname(c.name) ? c.name : '';
    renaming = true;
  }
  async function doRename() {
    if (!c || !nameOk) return;
    saving = true;
    try {
      const done = noteMode ? await setClientNote(c.mac, newName) : await renameClient(c.mac, newName);
      if (done) renaming = false;
    } finally { saving = false; }
  }

  /* ── 新建定时任务：先选模板，再定时间和重复 ── */
  let tpl = $state.raw<TaskTemplate | null>(null);
  let tTime = $state('');
  let tRepeat = $state<Repeat>('daily');
  let tScene = $state('');
  let tSaving = $state(false);
  $effect(() => { if (ui.sheet?.kind !== 'newtask') tpl = null; });
  function pickTpl(t: TaskTemplate) { tpl = t; tTime = t.time; tRepeat = t.repeat; tScene = s.scenes[0]?.id ?? ''; }
  async function createTask() {
    if (!tpl) return;
    tSaving = true;
    try { await addTaskFromTemplate(tpl, tTime, tRepeat, tpl.scene ? tScene : undefined); } finally { tSaving = false; }
  }

  /* ── 场景编辑：代理模式、Wi-Fi、分组切到哪个节点、暂停哪些设备 ── */
  const ICONS: Scene['icon'][] = ['home', 'spark', 'bolt', 'leaf', 'warn'];
  let scName = $state('');
  let scIcon = $state<Scene['icon']>('spark');
  let scMode = $state('');
  let scW2 = $state('');
  let scW5 = $state('');
  let scSel = $state<{ group: string; node: string }[]>([]);
  let scBlock = $state<string[]>([]);
  let scSaving = $state(false);
  let scFor = '';
  const selectors = $derived((s.proxies?.groups ?? []).filter(g => g.type === 'Selector' && !g.hidden));
  $effect(() => {
    const v = ui.sheet;
    if (v?.kind !== 'scene') { scFor = ''; return; }
    const key = v.id ?? 'new';
    if (scFor === key) return;
    scFor = key;
    const sc = v.id ? s.scenes.find(x => x.id === v.id) : undefined;
    scName = sc?.name ?? ''; scIcon = sc?.icon ?? 'spark'; scMode = ''; scW2 = ''; scW5 = ''; scSel = []; scBlock = [];
    for (const a of sc?.actions ?? []) {
      const st = parseStep(a);
      if (!st) continue;
      if (st.kind === 'mode') scMode = st.mode;
      else if (st.kind === 'wifi') { if (st.band !== '5g') scW2 = st.on ? 'on' : 'off'; if (st.band !== '2g') scW5 = st.on ? 'on' : 'off'; }
      else if (st.kind === 'select') scSel.push({ group: st.group, node: st.node });
      else if (st.kind === 'block' && st.on) scBlock.push(st.mac);
    }
  });
  const scSteps = $derived.by(() => {
    const out: Step[] = [];
    if (scMode) out.push({ kind: 'mode', mode: scMode as 'rule' });
    if (scW2 && scW2 === scW5) out.push({ kind: 'wifi', band: 'all', on: scW2 === 'on' });
    else {
      if (scW2) out.push({ kind: 'wifi', band: '2g', on: scW2 === 'on' });
      if (scW5) out.push({ kind: 'wifi', band: '5g', on: scW5 === 'on' });
    }
    for (const x of scSel) if (x.group && x.node) out.push({ kind: 'select', group: x.group, node: x.node });
    for (const mac of scBlock) out.push({ kind: 'block', mac, on: true });
    return out.map(stepOf);
  });
  const scImpact = $derived(sceneImpact(scSteps, mac => s.clients.find(c => c.mac === mac)?.name));
  const scOk = $derived(isNote(scName.trim()) && scSteps.length > 0);
  function addSel() { const g = selectors[0]; if (g) scSel.push({ group: g.name, node: g.now }); }
  function toggleBlock(mac: string) { scBlock = scBlock.includes(mac) ? scBlock.filter(m => m !== mac) : [...scBlock, mac]; }
  async function doSaveScene() {
    if (!scOk) return;
    scSaving = true;
    const v = ui.sheet;
    try { await saveScene({ id: v?.kind === 'scene' ? v.id : undefined, name: scName.trim(), icon: scIcon, actions: scSteps, lines: scImpact.lines }); } finally { scSaving = false; }
  }

  /** 分流选项不可用的原因（插件探测结果）；演示模式全部可用 */
  function policyOff(k: ClientPolicy): string | undefined {
    if (k === 'direct' && !s.has('client-policy')) return s.limit('client-policy') ?? '插件不支持';
    if (k === 'proxy') return s.limit('policy-proxy');
    return undefined;
  }
</script>

<style>
  .rename { display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 8px; align-items: center; margin-top: 12px; }
  .rename input { min-width: 0; height: 40px; border-radius: 12px; border: 1.5px solid var(--line-2); background: var(--s2); color: var(--ink); padding: 0 12px; font: 500 14px var(--mono); outline: none; }
  .rename input:focus { border-color: var(--lime); }
  .rename input[aria-invalid='true'] { border-color: var(--coral); }
  .rename small { grid-column: 1 / -1; font-size: 11px; line-height: 1.5; color: var(--ink-3); }
  .rename small.bad { color: var(--coral); }
  .rename input.note { font-family: var(--sans); }
  .opt:disabled { opacity: .45; }
  .seg-icons { display: flex; gap: 8px; margin-top: 10px; }
  .seg-icons button { width: 40px; height: 40px; border-radius: 12px; border: 1.5px solid var(--line-2); background: var(--s2); color: var(--ink-2); display: grid; place-items: center; }
  .seg-icons button.on { border-color: var(--lime); color: var(--lime-t); }
  .seg-icons :global(svg) { width: 18px; height: 18px; }
  .sc-wifi { display: grid; grid-template-columns: 3em minmax(0, 1fr); gap: 8px; align-items: center; margin-top: 6px; font: 500 12px var(--mono); color: var(--ink-3); }
  .sc-sel { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1fr) 32px; gap: 6px; margin-top: 8px; }
  .sc-sel select { min-width: 0; height: 38px; border-radius: 10px; border: 1.5px solid var(--line-2); background: var(--s2); color: var(--ink); padding: 0 8px; font: 500 13px var(--sans); }
  .sc-sel .x { border: 0; background: none; color: var(--ink-3); display: grid; place-items: center; }
  .sc-sel .x :global(svg) { width: 16px; height: 16px; }
  .chips2.pick button { border: 1.5px solid var(--line-2); background: var(--s2); color: var(--ink-2); border-radius: 99px; padding: 6px 12px; font: 500 12px var(--sans); }
  .chips2.pick button.on { border-color: var(--coral); color: var(--coral); }
  .sc-impact { list-style: none; margin: 6px 0 0; padding: 0; font-size: 12px; line-height: 1.7; color: var(--ink-2); }
  .sc-impact li::before { content: '· '; }
  .sc-impact li.x { color: var(--coral); }
  .sc-impact li.w { color: var(--amber); }
</style>

<div class="scrim" id="dscrim" class:show={!!ui.sheet} role="presentation" onclick={e => e.target === e.currentTarget && closeSheet()}>
  <div class="sheet dsheet" role="dialog" aria-modal="true">
    <span class="grab"></span>
    {#if view?.kind === 'client' && c}
      {@const color = clientColor(c)}
      <div class="dhead">
        <span class="av" style="background:{color}38;color:{color}"><Icon name={clientIcon(c)} /></span>
        <div><h3>{c.name}{#if c.isSelf}<em class="tag me">本机</em>{/if}</h3><p class="mono">{c.ip} · {c.mac}{#if c.hostname} · {c.hostname}{/if}</p></div>
        {#if conn.router}<button class="btn sm" onclick={() => (renaming ? (renaming = false) : startRename())}>{renaming ? '取消' : noteMode ? '备注' : '改名'}</button>{/if}
      </div>
      {#if renaming}
        <div class="rename">
          {#if noteMode}
            <input class="note" bind:value={newName} placeholder="例如 客厅电视" maxlength="24" autocomplete="off" enterkeyhint="done" onkeydown={e => e.key === 'Enter' && doRename()} aria-label="备注" aria-invalid={!nameOk} />
            <button class="btn sm pri" disabled={!nameOk || saving || (!newName.trim() && !ctl?.note)} onclick={doRename}>{saving ? '保存中' : newName.trim() ? '保存' : '清除'}</button>
            <small class:bad={!nameOk}>可以写中文，最多 24 个字，不能有引号和反斜杠。备注存在路由器上，换手机也在；清空后显示回主机名{c.hostname ? `（${c.hostname}）` : ''}。</small>
          {:else}
            <input bind:value={newName} placeholder="例如 Living-Room-TV" maxlength="63" autocomplete="off" autocapitalize="off" spellcheck="false" enterkeyhint="done" onkeydown={e => e.key === 'Enter' && doRename()} aria-label="新名字" aria-invalid={!!newName.trim() && !nameOk} />
            <button class="btn sm pri" disabled={!nameOk || saving} onclick={doRename}>{saving ? '保存中' : '保存'}</button>
            <small class:bad={!!newName.trim() && !nameOk}>只能用英文字母、数字和连字符，最长 63 位：名字会写进路由器的 DHCP 主机名。{s.needPlugin ? '装了 HomeNet 插件就能写中文备注。' : ''}</small>
          {/if}
        </div>
      {/if}
      <div class="dstats">
        <div><small>下载</small><b class="disp">{ctl?.blocked ? '—' : mbs(c.rate.down)}<u>MB/s</u></b></div>
        <div><small>上传</small><b class="disp" style="color:var(--sky)">{ctl?.blocked ? '—' : mbs(c.rate.up)}<u>MB/s</u></b></div>
        <div><small>今天</small><b class="disp">{gb(c.todayBytes ?? 0, 2)}<u>GB</u></b></div>
      </div>
      {#if ctl}
        <div class="lbl" style="margin-top:16px">代理方式<span class="r mono dim">按 MAC 区分</span></div>
        <div class="opts">
          {#each POLICY as p (p.k)}
            {@const off = ctl.policy !== p.k ? policyOff(p.k) : undefined}
            <button class="opt" class:on={ctl.policy === p.k} disabled={!!off} title={off} onclick={() => setClientPolicy(c.mac, p.k)}><span class="oic"><Icon name={p.ic} /></span><b>{p.name}</b><small>{off ? '暂不可用' : p.desc}</small></button>
          {/each}
        </div>
        {#if policyOff('direct') || policyOff('proxy')}
          <p class="hint2"><Icon name="info" /><span>{[policyOff('direct') && `全部直连：${policyOff('direct')}`, policyOff('proxy') && `全部代理：${policyOff('proxy')}`].filter(Boolean).join('；')}</span></p>
        {/if}
        {#if s.limit('client-limit')}<p class="hint2"><Icon name="warn" /><span>{s.limit('client-limit')}</span></p>{/if}
        <div class="lbl" style="margin-top:16px">限速</div>
        <Chan style="margin-top:8px" options={LIMITS} value={String(ctl.limitMbps)} onpick={k => setClientLimit(c.mac, +k)} />
      {/if}
      <div class="swrow"><b>固定 IP</b><Switch on={c.staticLease} onchange={v => setClientFixed(c.mac, v)} label="固定 IP" /><small>每次连上都分配 {c.ip}</small></div>
      {#if ctl}
        <div class="swrow"><b>暂停上网</b><Switch on={ctl.blocked} onchange={v => setClientBlocked(c.mac, v)} label="暂停上网" /><small>还能连 Wi-Fi，但上不了外网</small></div>
        {#if ctl.topDomains.length}
          <div class="lbl" style="margin-top:12px">今天常去</div>
          <div class="chips2" style="margin-top:8px">{#each ctl.topDomains as t (t.domain)}<span>{t.domain} {gb(t.bytes)}G</span>{/each}</div>
        {/if}
      {:else if s.needPlugin}
        <PluginNeeded what="中文备注、每台设备的网速和今日流量、代理方式、限速、暂停上网" />
      {/if}
      <div class="acts" style="margin-top:18px;grid-template-columns:1fr"><button class="btn" onclick={closeSheet}>完成</button></div>
    {:else if view?.kind === 'newtask'}
      <h3 style="margin:6px 0 4px;font-size:19px">新建定时任务</h3>
      {#if !tpl}
        <p class="what" style="margin:0 0 14px;font:500 12px var(--mono);color:var(--ink-3)">由路由器的 cron 执行，手机关了也照常跑</p>
        <div class="tpls">
          {#each TASK_TEMPLATES as t (t.name)}
            <button class="opt" onclick={() => pickTpl(t)}><span class="oic"><Icon name={t.icon} /></span><b style="font-family:var(--sans)">{t.name}</b><small>{t.desc}</small></button>
          {/each}
        </div>
        <div class="acts" style="margin-top:16px;display:grid"><button class="btn" onclick={closeSheet}>取消</button></div>
      {:else}
        <p class="what" style="margin:0 0 6px;font:500 12px var(--mono);color:var(--ink-3)">{tpl.name} · {tpl.desc}</p>
        <div class="qedit">
          <label><span>时间</span><input type="time" bind:value={tTime} aria-label="时间" /></label>
          {#if tpl.scene}
            {#if s.scenes.length}
              <label><span>场景</span><select bind:value={tScene}>{#each s.scenes as sc (sc.id)}<option value={sc.id}>{sc.name}</option>{/each}</select></label>
            {:else}<small>还没有场景，先在首页“场景 · 编辑”里建一个。</small>{/if}
          {/if}
        </div>
        <Chan style="margin-top:12px" options={REPEATS} value={tRepeat} onpick={k => (tRepeat = k as Repeat)} />
        {#if tpl.pair}<p class="hint2"><Icon name="info" /><span>会同时建一个“{tpl.pair.name}”（{tpl.pair.time}，同样的重复方式），两个都可以单独停用。</span></p>{/if}
        <div class="acts" style="margin-top:16px"><button class="btn" onclick={() => (tpl = null)}>返回</button><button class="btn pri" disabled={tSaving || (tpl.scene && !tScene)} onclick={createTask}>{tSaving ? '创建中' : '创建'}</button></div>
      {/if}
    {:else if view?.kind === 'scene'}
      <h3 style="margin:6px 0 4px;font-size:19px">{view.id ? '编辑场景' : '新建场景'}</h3>
      <p class="what" style="margin:0 0 10px;font:500 12px var(--mono);color:var(--ink-3)">切换时由路由器一次改好下面几项；留空的项不动</p>
      <div class="qedit" style="margin-top:0">
        <label><span>名字</span><input class="note" bind:value={scName} maxlength="24" placeholder="例如 专注" aria-invalid={!!scName.trim() && !isNote(scName.trim())} /></label>
      </div>
      <div class="seg-icons">{#each ICONS as ic (ic)}<button class:on={scIcon === ic} onclick={() => (scIcon = ic)} aria-label={ic}><Icon name={ic} /></button>{/each}</div>
      <div class="lbl" style="margin-top:14px">代理模式</div>
      <Chan style="margin-top:6px" options={[['', '不变'], ['rule', '规则'], ['global', '全局'], ['direct', '直连']]} value={scMode} onpick={k => (scMode = k)} />
      <div class="lbl" style="margin-top:14px">Wi-Fi</div>
      <div class="sc-wifi">
        <span>2.4G</span><Chan options={[['', '不变'], ['on', '开'], ['off', '关']]} value={scW2} onpick={k => (scW2 = k)} />
        <span>5G</span><Chan options={[['', '不变'], ['on', '开'], ['off', '关']]} value={scW5} onpick={k => (scW5 = k)} />
      </div>
      <div class="lbl" style="margin-top:14px">分组切到<span class="r"><button class="btn sm" disabled={!selectors.length} onclick={addSel}>加一项</button></span></div>
      {#each scSel as x, i (i)}
        {@const g = selectors.find(y => y.name === x.group)}
        <div class="sc-sel">
          <select bind:value={x.group} onchange={() => (x.node = selectors.find(y => y.name === x.group)?.now ?? '')} aria-label="分组">{#each selectors as y (y.name)}<option value={y.name}>{y.name}</option>{/each}</select>
          <select bind:value={x.node} aria-label="节点">{#each g?.all ?? [] as n (n)}<option value={n}>{n}</option>{/each}</select>
          <button class="x" aria-label="去掉" onclick={() => scSel.splice(i, 1)}><Icon name="x" /></button>
        </div>
      {:else}
        <p class="hint2" style="margin-top:6px"><Icon name="info" /><span>{selectors.length ? '不切分组' : '代理还没连上，读不到分组'}</span></p>
      {/each}
      <div class="lbl" style="margin-top:14px">暂停这些设备上网</div>
      <div class="chips2 pick" style="margin-top:8px">{#each s.clients as c (c.mac)}<button class:on={scBlock.includes(c.mac)} onclick={() => toggleBlock(c.mac)}>{c.name}</button>{/each}</div>
      {#if scSteps.length}
        <div class="lbl" style="margin-top:14px">切换时会</div>
        <ul class="sc-impact">{#each scImpact.lines as [k, t], i (i)}<li class={k}>{t}</li>{/each}</ul>
      {/if}
      <div class="acts" style="margin-top:16px">
        {#if view.id}<button class="btn danger" onclick={() => view.kind === 'scene' && view.id && deleteScene(view.id)}>删除</button>{:else}<button class="btn" onclick={closeSheet}>取消</button>{/if}
        <button class="btn pri" disabled={!scOk || scSaving} onclick={doSaveScene}>{scSaving ? '保存中' : '保存'}</button>
      </div>
    {/if}
  </div>
</div>
