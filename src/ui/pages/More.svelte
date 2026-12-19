<script lang="ts">
  import { onMount } from 'svelte';
  import { store as s, conn, keyLine, settings, saveSettings, loadMore, showIp, type Theme, type NotifyMode } from '../../lib/store.svelte';
  import { watchState, setNotifyMode, changeWatch, checkNowAction } from '../../lib/watch-run.svelte';
  import { remote, refreshRemote, route, lanSubnet, type Route } from '../../lib/remote.svelte';
  import { editCurrentProfile } from '../../lib/profile-actions';
  import { toast, openSheet, openScreen } from '../../lib/ui.svelte';
  import { modulesText } from '../../lib/profile-actions';
  import { readAllAlerts, setThreshold, setKeyLineAlert, toggleTask, removeTask, backupRouter, restoreBackup, downloadBackup, logout, setHold, setQuota, setAlertWebhook, enableGateway, disableGateway, testGateway } from '../../lib/actions';
  import { usageView } from '../../lib/usage';
  import { describeAction } from '../../lib/sched';
  import { ago, gb, when } from '../../lib/format';
  import type { LogStatus } from '../../lib/types';
  import Icon from '../parts/Icon.svelte';
  import PluginNeeded from '../parts/PluginNeeded.svelte';
  import type { PluginState } from '../../lib/store.svelte';
  import Switch from '../parts/Switch.svelte';
  import Chan from '../parts/Chan.svelte';

  let ttl = $state(0);
  const PLUGIN_TEXT: Record<PluginState, string> = { none: '不适用', checking: '检测中', missing: '没装', ok: '已安装', error: '检测失败（连不上路由器）' };

  onMount(() => {
    loadMore();
    refreshRemote();
    conn.router?.sessionTtl().then(t => (ttl = t), () => {});
  });

  /* ── 流量 ── */
  const u = $derived(s.usage);
  const uv = $derived(u ? usageView(u) : null);
  const used = $derived(uv?.used ?? 0);
  const days = $derived(u?.daily.length ?? 0);
  const avg = $derived(uv && uv.elapsed ? used / uv.elapsed : 0);
  const monthLen = $derived(new Date(new Date().getFullYear(), new Date().getMonth() + 1, 0).getDate());
  const est = $derived(uv?.forecast ?? 0);
  const over = $derived(!!uv?.over);

  /* ── 套餐：总量（GB）和每月重置日，存在路由器插件里 ── */
  let editQuota = $state(false);
  let qGb = $state('');
  let qDay = $state('1');
  let qDaily = $state('');
  function startQuota() {
    qGb = u && u.quota ? String(Math.round(u.quota / 1024 ** 3)) : '';
    qDaily = u?.dayQuota ? String(Math.round(u.dayQuota / 1024 ** 3)) : '';
    qDay = String(u?.resetDay ?? 1);
    editQuota = true;
  }
  const qOk = $derived(/^\d{0,6}$/.test(qGb.trim()));
  const qDailyOk = $derived(/^\d{0,5}$/.test(qDaily.trim()));
  async function saveQuota() {
    if (!qOk || !qDailyOk) return;
    if (await setQuota(Number(qGb.trim() || 0) * 1024 ** 3, Number(qDay), Number(qDaily.trim() || 0) * 1024 ** 3)) editQuota = false;
  }
  /** 今天用了每日限额的多少 */
  const dayPct = $derived(u?.dayQuota ? ((u.daily.at(-1) ?? 0) / u.dayQuota) * 100 : null);

  /* ── 告警推送地址 ── */
  let hook = $state('');
  let hookEditing = $state(false);
  function startHook() { hook = s.thresholds?.webhook ?? ''; hookEditing = true; }
  async function saveHook() { if (await setAlertWebhook(hook)) hookEditing = false; }
  const C = 2 * Math.PI * 42;
  const lead = $derived((new Date(new Date().getFullYear(), new Date().getMonth(), 1).getDay() + 6) % 7);
  const maxDay = $derived(u ? Math.max(...u.daily) : 1);

  /* ── 告警 ── */
  const unread = $derived(s.alerts.filter(a => a.unread).length);
  /* ── 提醒（这台手机自己检查，不需要插件） ── */
  const w = settings.watch;
  const NOTIFY_HINT: Record<NotifyMode, string> = {
    app: '只在打开 App 时检查，结果用 App 里的提示显示。',
    sys: '打开 App 时每 30 秒检查一次，异常时发系统通知。',
    bg: '另外在后台最短每 15 分钟检查一次（安卓 JobScheduler），App 关掉、手机锁屏也会提醒；系统省电策略可能推迟检查。',
  };
  const WATCH_NAME: Record<string, string> = { router: '路由器连不上', mihomo: '代理连不上', ufi: 'F50 连不上', temp: 'F50 温度高', exit: '出口不对' };
  const canExit = !!(keyLine.group && keyLine.checkUrl && keyLine.expectIp);
  function stepTemp(d: number) { changeWatch({ temp: Math.min(90, Math.max(40, (w.temp ?? 60) + d)) }); }
  const lastRun = $derived(watchState.bg?.lastRun);

  /* ── 操作记录 ── */
  let lf = $state<'all' | LogStatus>('all');
  const LF: ['all' | LogStatus, string][] = [['all', '全部'], ['ok', '成功'], ['rb', '已恢复'], ['err', '失败']];
  const logShown = $derived(lf === 'all' ? s.log : s.log.filter(l => l.status === lf));
  const cnt = (k: 'all' | LogStatus) => (k === 'all' ? s.log.length : s.log.filter(l => l.status === k).length);

  /* ── 设置 ── */
  function setTheme(t: Theme) { settings.theme = t; saveSettings(); }
  function setRefresh(v: string) { settings.refresh = +v; saveSettings(); toast(`改为每 ${v} 秒刷新`); }
  function holdPick(v: string) { setHold(+v); saveSettings(); }
  function setHideIp(v: boolean) { settings.hideIp = v; saveSettings(); toast(v ? '出口 IP 后两位已隐藏' : '出口 IP 完整显示'); }
  function setSaver(v: boolean) { settings.saver = v; saveSettings(); toast(v ? '省电模式已开启：关掉毛玻璃和装饰动画' : '省电模式已关闭'); }

  /* ── 远程访问 ── */
  const ROUTE_TAG: Record<Route, string> = { home: '在家', subnet: '远程中', alt: '远程中', unknown: '已检测' };
  const ROUTE_TEXT: Record<Route, string> = {
    home: '连着 Wi-Fi，走局域网',
    subnet: '经 Tailscale 子网路由连到家里',
    alt: conn.profile.gateway ? '局域网连不上，经远程通道连到家里' : '局域网连不上，改用 Tailscale 备用地址',
    unknown: '浏览器里读不到手机的网络状态',
  };
  const gw = conn.profile.gateway;
  const hasAlt = !!(conn.profile.router?.remoteUrl || conn.profile.mihomo?.remoteUrl || conn.profile.ufi?.remoteUrl);
  const tsSteps = $derived([
    { t: '路由器装 Tailscale', done: !!remote.router?.installed, d: 'LuCI → 系统 → 软件包 搜 tailscale 安装；或者 SSH 里执行 apk add tailscale（旧版 opkg install tailscale），再 /etc/init.d/tailscale enable 和 start。' },
    { t: '登录授权', done: !!remote.router?.ip, d: `SSH 到路由器执行 tailscale up --advertise-routes=${lanSubnet()} --accept-dns=false，在浏览器里打开它给的链接登录。F50 等别的网段也要访问的话，把网段用逗号加在后面。` },
    { t: '批准子网路由', done: route() === 'subnet', d: 'Tailscale 网页控制台 → Machines → 路由器右边 ⋯ → Edit route settings，勾选网段保存；同一菜单里点 Disable key expiry，免得半年后过期、人不在家没法重新登录。不想开子网路由，就在配置里给各模块填 Tailscale 备用地址（100.x）。' },
    { t: '手机装 Tailscale', done: !!remote.phone?.tailscaleIp, d: '装 Tailscale App，用同一个账号登录并打开；安卓设置里打开 Use Tailscale subnets。' },
  ]);
  const curStep = $derived(tsSteps.findIndex(x => !x.done));
  let openStep = $state(-1);
  const kind = conn.profile.mihomo?.kind ?? 'mihomo';
  const about = $derived([
    s.board && ['路由器', `${s.board.release} · ${s.board.model}`],
    s.mihomoVersion && [kind, `mihomo ${s.mihomoVersion}`],
    s.ufi && ['F50', `${s.ufi.firmware} · UFI-TOOLS ${s.ufi.ufiVersion}`],
    ['HomeNet', `0.2.0 · ${conn.profile.demo ? '演示模式，数据都是假的' : conn.profile.gateway ? '数据只在设备和这台手机之间传；在外面时经你自己的服务器转发' : '数据只在设备和这台手机之间传，不经过任何外部服务器'}`],
  ].filter(Boolean) as [string, string][]);
</script>

<main class="page">
  {#if u}
    <section class="card pad full">
      <div class="lbl">流量 · {new Date().getMonth() + 1} 月<span class="r mono dim">每月 {u.resetDay} 日重置{u.resetDay !== 1 && uv ? ` · 本期到 ${uv.endLabel}` : ''}</span></div>
      <div class="usage-top">
        <svg class="uring" viewBox="0 0 100 100"><circle cx="50" cy="50" r="42" fill="none" stroke="var(--s3)" stroke-width="10" /><circle cx="50" cy="50" r="42" fill="none" stroke={over ? 'var(--amber)' : 'var(--lime)'} stroke-width="10" stroke-linecap="round" stroke-dasharray={C} stroke-dashoffset={C * (1 - Math.min(1, u.quota ? used / u.quota : 0))} transform="rotate(-90 50 50)" /><text x="50" y="50" text-anchor="middle" font-family="Bricolage Grotesque" font-weight="800" font-size="22" fill="var(--ink)">{gb(used)}</text><text x="50" y="66" text-anchor="middle" font-family="Geist Mono" font-size="9" fill="var(--ink-3)">{u.quota ? `/ ${gb(u.quota, 0)} GB` : 'GB · 没设套餐'}</text></svg>
        <div class="ustats">
          <div class:warnbox={dayPct != null && dayPct >= (s.thresholds?.quota ?? 80)}><small>今天{u.dayQuota ? ` · 日限 ${gb(u.dayQuota, 0)} GB` : ''}</small><b class="disp">{gb(u.daily.at(-1) ?? 0)}<u>GB</u></b>{#if dayPct != null && dayPct >= 100}<em>已到日限</em>{:else if dayPct != null && dayPct >= (s.thresholds?.quota ?? 80)}<em>已用 {Math.floor(dayPct)}%</em>{/if}</div>
          <div><small>日均</small><b class="disp">{gb(avg)}<u>GB</u></b></div>
          <div class:warnbox={over}><small>按现在速度，{u.resetDay === 1 ? '月底' : '本期结束'}</small><b class="disp">{gb(est, 0)}<u>GB</u></b>{#if over}<em>会超 {gb(est - u.quota, 0)} GB</em>{/if}</div>
        </div>
      </div>
      <div class="cal">
        {#each ['一', '二', '三', '四', '五', '六', '日'] as d (d)}<span class="wd">{d}</span>{/each}
        {#each Array(lead) as _, i (i)}<span></span>{/each}
        {#each Array(monthLen) as _, i (i)}
          {@const v = u.daily[i]}
          {@const a = v ? 0.18 + (v / maxDay) * 0.82 : 0}
          <span class="day" class:fut={v === undefined} class:today={i === days - 1} class:hi={a >= 0.9} style={v ? `--a:${a.toFixed(2)}` : ''} title={v ? `${i + 1}日 ${gb(v)} GB` : ''}>{i + 1}</span>
        {/each}
      </div>
      {#if editQuota}
        <div class="qedit">
          <label><span>套餐总量</span><input inputmode="numeric" bind:value={qGb} placeholder="0 = 不设" maxlength="6" aria-invalid={!qOk} /><em>GB</em></label>
          <label><span>每日限额</span><input inputmode="numeric" bind:value={qDaily} placeholder="0 = 不限" maxlength="5" aria-invalid={!qDailyOk} /><em>GB</em></label>
          <label><span>每月重置日</span><select bind:value={qDay}>{#each Array(31) as _, i (i)}<option value={String(i + 1)}>{i + 1} 日</option>{/each}</select></label>
          <small>没有那一天的月份按月底算。流量按路由器 WAN 口统计，和运营商（随身 Wi-Fi）的计数可能有出入。月流量和每日限额都按下面“告警”里的百分比提醒，用满每日限额时再提醒一次。</small>
          <div class="actions" style="margin-top:4px"><button class="btn" onclick={() => (editQuota = false)}>取消</button><button class="btn pri" disabled={!qOk || !qDailyOk} onclick={saveQuota}>保存</button></div>
        </div>
      {:else}
        <div class="actions"><button class="btn" onclick={startQuota}><Icon name="cell" />{u.quota ? `套餐 ${gb(u.quota, 0)} GB${u.dayQuota ? ` · 日限 ${gb(u.dayQuota, 0)} GB` : ''} · 修改` : '设置套餐'}</button></div>
      {/if}
    </section>
  {/if}

  <section class="card">
    <div class="ghead"><div class="t"><b>提醒</b><small>这台手机自己检查 · {watchState.active.length ? `${watchState.active.length} 项异常` : watchState.lastAt ? `${when(watchState.lastAt)} 检查过，正常` : '还没检查'}</small></div><button class="btn sm" onclick={checkNowAction}>立即检查</button></div>
    {#if watchState.active.length}
      <ul class="alist">{#each watchState.active as k (k)}<li class="unread"><span class="lv warn"></span><b>{WATCH_NAME[k]}</b><small>已经提醒过，恢复时会再通知一次</small></li>{/each}</ul>
    {/if}
    <div class="pad" style="padding-top:4px">
      <div class="swrow"><b>设备掉线</b><Switch on={w.offline} onchange={v => changeWatch({ offline: v })} label="设备掉线提醒" /><small>别的设备连得上、某台连不上时提醒；全都连不上算手机不在家</small></div>
      {#if conn.ufi}
        <div class="swrow"><b>F50 温度超过</b><span class="stepper"><button aria-label="降低" onclick={() => stepTemp(-1)}>−</button><output>{w.temp ?? 60}°</output><button aria-label="升高" onclick={() => stepTemp(1)}>+</button></span><small>{s.ufi ? `现在 ${s.ufi.temps.board}°，` : ''}降到门限以下 3° 才算恢复</small></div>
      {/if}
      {#if canExit}
        <div class="swrow"><b>{keyLine.name} 出口不对</b><Switch on={w.exit} onchange={v => changeWatch({ exit: v })} label="出口不对提醒" /><small>出口不是 {showIp(keyLine.expectIp!)} 时提醒；手机不在家里网络时核对不准</small></div>
      {/if}
      <div class="lbl" style="margin-top:14px">提醒方式</div>
      <Chan style="margin-top:8px" options={[['app', 'App 内'], ['sys', '系统通知'], ['bg', '后台检查']]} value={w.mode} onpick={k => setNotifyMode(k as NotifyMode)} />
      <p class="hint2"><Icon name="info" /><span>{NOTIFY_HINT[w.mode]}{#if w.mode === 'bg'}{conn.profile.demo ? ' 演示模式不在后台检查。' : watchState.bg ? (lastRun ? ` 上次后台检查 ${when(lastRun)}${watchState.bg.lastResult ? ' · ' + watchState.bg.lastResult : ''}。` : ' 后台还没检查过。') : ''}{/if}</span></p>
    </div>
  </section>

  {#if s.needPlugin}
    <section class="card pad">
      <div class="lbl">路由器插件</div>
      <PluginNeeded what="由路由器判定的告警、定时任务、流量日历和套餐、配置备份下载、操作记录" onfound={loadMore} />
    </section>
  {/if}

  {#if conn.plugin && s.has('alerts') && s.thresholds}
    {@const t = s.thresholds}
    <section class="card">
      <div class="ghead"><div class="t"><b>告警</b><small>{unread ? `${unread} 条未读` : '全部已读'}</small></div>{#if unread}<button class="btn sm" onclick={readAllAlerts}>全部已读</button>{/if}</div>
      <ul class="alist">
        {#each s.alerts as a (a.id)}<li class:unread={a.unread}><span class="lv {a.level}"></span><b>{a.title}</b><time>{ago(a.time)}</time><small>{a.detail}</small></li>{/each}
      </ul>
      <div class="pad" style="padding-top:4px">
        <div class="lbl">提醒条件</div>
        {#each [['temp', '°', 'F50 温度超过', 'F50 到一定温度会自己限速'], ['quota', '%', u?.dayQuota ? '月流量、日流量用到' : '月流量用到', u?.quota ? `按套餐 ${gb(u.quota, 0)} GB${u.dayQuota ? `、日限 ${gb(u.dayQuota, 0)} GB` : ''} 算` : '先在上面设置套餐'], ['wan', ' 次', 'WAN 每小时断开超过', '每断开一次算一次，一小时没断就报恢复']].filter(([k]) => k !== 'temp' || !s.limit('alert-temp')) as [k, unit, name, sub] (k)}
          {@const kk = k as 'temp' | 'quota' | 'wan'}
          <div class="swrow"><b>{name}</b><span class="stepper"><button aria-label="减少" onclick={() => setThreshold(kk, -1)}>−</button><output>{t[kk]}{unit}</output><button aria-label="增加" onclick={() => setThreshold(kk, 1)}>+</button></span><small>{sub}</small></div>
        {/each}
        {#if !s.limit('alert-exit')}
          <div class="swrow"><b>{keyLine.name} 出口变化</b><Switch on={t.keyLineExit} onchange={setKeyLineAlert} label="出口变化提醒" /><small>{keyLine.expectIp ? `不是 ${showIp(keyLine.expectIp)} 时马上提醒` : '出口 IP 变了就提醒'}</small></div>
        {/if}
        {#if t.webhook != null}
          <div class="lbl" style="margin-top:12px">推送到手机<span class="r mono dim">{t.webhook ? '已设置' : '没设置'}</span></div>
          {#if hookEditing}
            <div class="qedit">
              <label class="wide"><input bind:value={hook} placeholder="https://ntfy.sh/你的主题" maxlength="300" autocomplete="off" autocapitalize="off" spellcheck="false" inputmode="url" /></label>
              <small>路由器出告警时 POST 一份 JSON（title、message、level）到这个地址，ntfy、Bark、Server 酱之类都能收。留空就不推送。</small>
              <div class="actions" style="margin-top:4px"><button class="btn" onclick={() => (hookEditing = false)}>取消</button><button class="btn pri" onclick={saveHook}>保存</button></div>
            </div>
          {:else}
            <p class="hint2"><Icon name="info" /><span>{t.webhook ? t.webhook : '告警由路由器每分钟判定，手机关了也会记录；想马上收到，可以填一个推送地址。'}</span></p>
            <div class="actions" style="margin-top:6px"><button class="btn sm" onclick={startHook}>{t.webhook ? '修改推送地址' : '填推送地址'}</button></div>
          {/if}
        {/if}
      </div>
    </section>
  {/if}

  {#if conn.plugin && s.has('tasks')}
    <section class="card">
      <div class="ghead"><div class="t"><b>定时任务</b><small>由路由器 cron 执行，手机关了也照常跑</small></div><button class="btn sm pri" onclick={() => openSheet({ kind: 'newtask' })}>新建</button></div>
      <div class="list">
        {#each s.tasks as t (t.id)}
          <div class="li task"><span class="ic" class:live={t.enabled}><Icon name={t.icon} /></span><b>{t.name}</b><small>{t.schedule} · {describeAction(t.action, s.scenes)}{t.enabled && t.next ? ' · 下次 ' + when(t.next) : ''}</small><span class="bk-acts"><button class="x" aria-label="删除 {t.name}" onclick={() => removeTask(t.id)}><Icon name="x" /></button><Switch on={t.enabled} onchange={() => toggleTask(t.id)} label={t.name} /></span></div>
        {:else}
          <p class="hint2" style="margin:0 16px 14px"><Icon name="info" /><span>还没有定时任务。点“新建”从模板开始，比如夜里关 Wi-Fi、每天备份。</span></p>
        {/each}
      </div>
    </section>
  {/if}

  <section class="card pad">
    <div class="lbl">远程访问{gw || remote.offer ? '' : ' · Tailscale'}<span class="r"><em class="tag" class:me={route() === 'subnet' || route() === 'alt'}>{remote.checkedAt ? ROUTE_TAG[route()] : '检测中'}</em></span></div>
    <p class="rdesc">在外面用手机流量时，也能控制家里的路由器、代理和 F50，不用在家里开放任何端口。</p>
    {#if gw || remote.offer}
      <ul class="tsrows">
        <li><b>通道</b><span>{new URL((gw ?? remote.offer)!.url).host}{remote.offer ? (remote.offer.running ? ' · 路由器已连上' : ' · 路由器没连上服务器') : ''}</span></li>
        <li><b>这台手机</b><span>{gw ? '已启用，局域网连不上时自动改用' : '还没启用'}</span></li>
        <li><b>现在</b><span>{ROUTE_TEXT[route()]}</span></li>
      </ul>
      <p class="hint2"><Icon name="info" /><span>手机不用开 VPN，代理 App 照常用。{gw ? '密钥存在系统 Keystore 里；路由器密码照样要验证。' : '启用后会把通道地址和密钥从路由器存到这台手机。'}</span></p>
      <div class="actions">{#if gw}<button class="btn" onclick={disableGateway}>关闭</button><button class="btn" onclick={testGateway}>测试通道</button>{:else}<button class="btn pri" onclick={enableGateway}>启用</button>{/if}</div>
    {:else}
    {#if remote.checkedAt}
      <ul class="tsrows">
        {#if conn.router}<li><b>路由器</b><span>{remote.router ? (remote.router.ip ? `已登录 · ${remote.router.ip}` : remote.router.running ? '在运行，还没登录' : remote.router.installed ? '装了，没在运行' : '没装') : '读不到（路由器连不上）'}</span></li>{/if}
        <li><b>这台手机</b><span>{remote.phone ? (remote.phone.tailscaleIp ? `已连 Tailscale · ${remote.phone.tailscaleIp}` : '没开 Tailscale') : '浏览器里读不到'}{remote.phone ? (remote.phone.wifi ? ' · Wi-Fi' : ' · 移动数据') : ''}</span></li>
        <li><b>现在</b><span>{ROUTE_TEXT[route()]}</span></li>
        <li><b>备用地址</b><span>{hasAlt ? '已填，局域网连不上时自动改用' : '没填（开了子网路由就不需要）'}</span></li>
      </ul>
    {/if}
    <ol class="steps">{#each tsSteps as st, i (st.t)}<li class:cur={i === curStep} class:done={st.done}><button onclick={() => (openStep = openStep === i ? -1 : i)} aria-expanded={openStep === i}><span>{st.done ? '✓' : i + 1}</span>{st.t}</button></li>{/each}</ol>
    {#if openStep >= 0}<p class="tsdetail"><b>{openStep + 1}. {tsSteps[openStep].t}</b>{tsSteps[openStep].d}</p>{/if}
    <p class="hint2"><Icon name="info" /><span>安卓同一时间只能开一个 VPN：在外面要用时先关手机上的代理 App，再开 Tailscale。{s.has('exit-check') ? '在外面时“出口核对”改由路由器经代理去核对（路由器插件）。' : '在外面时“出口核对”和对应的提醒会暂停（手机流量不经过家里的代理）；装了路由器插件可以由路由器来核对。'}</span></p>
    <div class="actions"><button class="btn" onclick={refreshRemote}>重新检测</button>{#if !conn.profile.demo}<button class="btn" onclick={editCurrentProfile}>填备用地址</button>{/if}</div>
    {/if}
  </section>

  {#if conn.plugin && s.has('backup')}
    <section class="card">
      <div class="ghead"><div class="t"><b>备份</b><small>路由器配置 · 代理配置 · 插件设置</small></div><button class="btn sm" onclick={backupRouter}>立即备份</button></div>
      <div class="list">
        {#each s.backups as b (b.id)}
          {@const label = `${when(b.time)} · ${b.auto ? '自动' : '手动'} · ${Math.round(b.size / 1024)} KB`}
          <div class="li"><span class="ic"><Icon name="down" /></span><b>{b.name}</b><small>{label}</small><span class="bk-acts"><button class="btn sm" onclick={() => downloadBackup(b.id)}>下载</button><button class="btn sm" onclick={() => restoreBackup(b.id, label)}>恢复</button></span></div>
        {:else}
          <p class="hint2" style="margin:0 16px 14px"><Icon name="info" /><span>还没有备份。点“立即备份”会在路由器上存一份（最多留 8 份），可以下载到手机。</span></p>
        {/each}
      </div>
    </section>
  {/if}

  {#if conn.plugin && s.has('log')}
    <section class="card full">
      <div class="ghead"><div class="t"><b>操作记录</b><small>最近 24 小时 · 保存在路由器上</small></div></div>
      <div class="cfilter">{#each LF as [k, n] (k)}<button class:on={lf === k} onclick={() => (lf = k)}>{n}<small>{cnt(k)}</small></button>{/each}</div>
      <ul class="log">
        {#each logShown as l (l.time + l.action)}<li><span class="st {l.status}"></span><b>{l.action}</b><time>{when(l.time, '')}</time><small>{l.detail}</small></li>{/each}
      </ul>
    </section>
  {/if}

  <section class="card">
    <div class="ghead"><div class="t"><b>设置</b><small>只影响这台手机</small></div></div>
    <div class="pad" style="padding-top:2px">
      <div class="lbl">外观</div>
      <Chan style="margin:6px 0 2px" options={[['auto', '跟随系统'], ['dark', '深色'], ['light', '浅色']]} value={settings.theme} onpick={setTheme} />
      <div class="lbl" style="margin-top:12px">危险操作长按时间</div>
      <Chan style="margin:6px 0 2px" options={[['600', '0.6 秒'], ['1000', '1 秒'], ['1500', '1.5 秒']]} value={String(settings.holdMs)} onpick={holdPick} />
      <div class="lbl" style="margin-top:12px">刷新间隔</div>
      <Chan style="margin:6px 0 2px" options={[['2', '2 秒'], ['5', '5 秒'], ['10', '10 秒']]} value={String(settings.refresh)} onpick={setRefresh} />
      <div class="swrow" style="margin-top:6px"><b>省电模式</b><Switch on={settings.saver} onchange={setSaver} label="省电模式" /><small>关掉毛玻璃和装饰动画</small></div>
      <div class="swrow"><b>隐藏出口 IP</b><Switch on={settings.hideIp} onchange={setHideIp} label="隐藏出口 IP" /><small>首页和代理页只显示前两位，比如 203.0.x.x，截图时用</small></div>
    </div>
    <div class="list" style="border-top:1px solid var(--line)">
      <div class="li"><span class="ic"><Icon name="home" /></span><b>当前配置</b><small>{conn.profile.name} · {modulesText(conn.profile)}</small><button class="btn sm" onclick={() => openScreen({ kind: 'profiles' })}>切换</button></div>
      {#if conn.router}
        <div class="li"><span class="ic"><Icon name="shield" /></span><b>路由器会话</b><small>{conn.profile.router?.username ?? 'root'} · {Math.round(ttl / 60)} 分钟后过期</small><button class="btn sm" onclick={logout}>退出</button></div>
        <div class="li"><span class="ic"><Icon name="plug" /></span><b>路由器插件</b><small>{PLUGIN_TEXT[s.pluginState]}{s.pluginInfo ? ` ${s.pluginInfo.version} · ${s.features.length} 项功能可用` : ''}</small></div>
      {/if}
    </div>
  </section>

  <section class="card">
    <div class="ghead"><div class="t"><b>关于</b><small>HomeNet · 家庭网络控制</small></div></div>
    <div class="list">{#each about as [n, sub] (n)}<div class="li"><span class="ic"><Icon name="info" /></span><b>{n}</b><small>{sub}</small></div>{/each}</div>
  </section>
</main>
