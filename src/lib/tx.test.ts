import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createTx, ROUTER_NOTE, type TxEnv, type TxView } from './tx';
import type { Rollback } from './types';

function memKV() {
  const m = new Map<string, string>();
  return {
    m,
    getItem: (k: string) => m.get(k) ?? null,
    setItem: (k: string, v: string) => void m.set(k, v),
    removeItem: (k: string) => void m.delete(k),
  };
}

function fakeRb(o: Partial<Rollback> = {}) {
  const calls = { confirm: 0, revert: 0 };
  const rb: Rollback = {
    id: 'rb1', timeout: 60,
    async confirm() { calls.confirm++; },
    async revert() { calls.revert++; },
    ...o,
  };
  return { rb, calls };
}

function setup(over: Partial<TxEnv> = {}) {
  const kv = memKV();
  const views: (TxView | null)[] = [];
  const notifier = { pending: vi.fn(), clear: vi.fn(), result: vi.fn() };
  const tx = createTx({ kv, notifier, onChange: v => views.push(v ? { ...v } : null), profileId: () => 'p1', ...over });
  const last = () => views.at(-1);
  return { tx, kv, notifier, views, last };
}

const flush = async () => { for (let i = 0; i < 5; i++) await Promise.resolve(); };

beforeEach(() => { vi.useFakeTimers(); vi.setSystemTime(1_000_000); });
afterEach(() => { vi.useRealTimers(); });

describe('事务：同一时间只有一个', () => {
  it('进行中时再开一个被拒绝', () => {
    const { tx } = setup();
    expect(tx.start({ title: 'a', sub: '', rollback: fakeRb().rb })).toBe(true);
    expect(tx.busy()).toBe(true);
    expect(tx.start({ title: 'b', sub: '', rollback: fakeRb().rb })).toBe(false);
  });

  it('结束后可以开下一个', async () => {
    const { tx } = setup();
    tx.start({ title: 'a', sub: '', rollback: fakeRb().rb, keep: true });
    await tx.keep();
    expect(tx.busy()).toBe(false);
    expect(tx.start({ title: 'b', sub: '', rollback: fakeRb().rb })).toBe(true);
  });
});

describe('倒计时', () => {
  it('按截止时间算剩余秒数，不按 tick 次数', () => {
    const { tx, last } = setup();
    tx.start({ title: 'a', sub: '', rollback: fakeRb({ timeout: 60 }).rb });
    expect(last()!.left).toBe(60);
    // 模拟 App 在后台 25 秒、定时器没跑
    vi.setSystemTime(1_000_000 + 25_000);
    tx.tick();
    expect(last()!.left).toBe(35);
  });

  it('App 计时的改动：到点调用 revert 写回旧值', async () => {
    const { tx, last } = setup();
    const { rb, calls } = fakeRb({ timeout: 5, revertBy: 'app' });
    const onRevert = vi.fn();
    tx.start({ title: '锁频', sub: '', rollback: rb, onRevert });
    await vi.advanceTimersByTimeAsync(5_000);
    await flush();
    expect(calls.revert).toBe(1);
    expect(onRevert).toHaveBeenCalled();
    expect(last()!.phase).toBe('rb');
    expect(last()!.title).toContain('已自动恢复');
  });

  it('设备自己回滚的改动：到点不调用 revert，只提示并刷新', async () => {
    const { tx, last } = setup();
    const { rb, calls } = fakeRb({ timeout: 5, revertBy: 'device', canRevertNow: false });
    const onRevert = vi.fn();
    tx.start({ title: 'Wi-Fi', sub: '', rollback: rb, onRevert });
    await vi.advanceTimersByTimeAsync(5_000);
    await flush();
    expect(calls.revert).toBe(0);
    expect(onRevert).toHaveBeenCalled();
    expect(last()!.phase).toBe('rb');
    expect(last()!.title).toContain('路由器已自动恢复');
  });

  it('写回旧值失败：如实显示失败，不说已恢复', async () => {
    const { tx, last, notifier } = setup();
    const { rb } = fakeRb({ timeout: 2, revert: async () => { throw new Error('连不上 F50'); } });
    tx.start({ title: '锁频', sub: '', rollback: rb });
    await vi.advanceTimersByTimeAsync(2_000);
    await flush();
    expect(last()!.phase).toBe('fail');
    expect(last()!.sub).toContain('连不上 F50');
    expect(notifier.result).toHaveBeenCalledWith(expect.stringContaining('失败'), expect.any(String));
  });

  it('结束后过一会儿收起', async () => {
    const { tx, last } = setup();
    tx.start({ title: 'a', sub: '', rollback: fakeRb().rb, keep: true });
    await tx.keep();
    expect(last()!.phase).toBe('ok');
    await vi.advanceTimersByTimeAsync(3_000);
    expect(last()).toBeNull();
  });
});

describe('保留和撤销', () => {
  it('保留：调用 confirm，不再到点恢复', async () => {
    const { tx } = setup();
    const { rb, calls } = fakeRb({ timeout: 5 });
    tx.start({ title: 'a', sub: '', rollback: rb, keep: true });
    await tx.keep();
    await vi.advanceTimersByTimeAsync(10_000);
    expect(calls.confirm).toBe(1);
    expect(calls.revert).toBe(0);
  });

  it('确认失败：路由器会自己回滚，提示用户', async () => {
    const { tx, last } = setup();
    const { rb } = fakeRb({ revertBy: 'device', canRevertNow: false, confirm: async () => { throw new Error('会话失效'); } });
    tx.start({ title: 'a', sub: '', rollback: rb, keep: true });
    await tx.keep();
    expect(last()!.phase).toBe('fail');
    expect(last()!.sub).toContain('自动恢复');
  });

  it('路由器的改动不能立即撤销：canRevert 为假，并给出原因', async () => {
    const { tx, last } = setup();
    const { rb, calls } = fakeRb({ revertBy: 'device', canRevertNow: false });
    tx.start({ title: 'a', sub: '', rollback: rb, keep: true });
    expect(last()!.canRevert).toBe(false);
    expect(last()!.note).toBe(ROUTER_NOTE);
    await tx.revert();
    expect(calls.revert).toBe(0);
    expect(tx.busy()).toBe(true);
  });

  it('App 计时的改动可以立即撤销', async () => {
    const { tx, last } = setup();
    const { rb, calls } = fakeRb();
    tx.start({ title: 'a', sub: '', rollback: rb });
    expect(last()!.canRevert).toBe(true);
    await tx.revert();
    expect(calls.revert).toBe(1);
    expect(last()!.phase).toBe('rb');
  });

  it('不显示保留按钮时 keep() 不生效', async () => {
    const { tx } = setup();
    const { rb, calls } = fakeRb();
    tx.start({ title: 'a', sub: '', rollback: rb });
    await tx.keep();
    expect(calls.confirm).toBe(0);
    expect(tx.busy()).toBe(true);
  });

  it('自定义结果文案', async () => {
    const { tx, last } = setup();
    tx.start({ title: '飞行模式中', sub: '', rollback: fakeRb().rb, messages: { revert: '飞行模式已关闭' } });
    await tx.revert();
    expect(last()!.title).toBe('飞行模式已关闭');
  });
});

describe('检测到网络通了就自动确认', () => {
  it('从 autoConfirmAfter 秒开始检测，连续两次通过才确认', async () => {
    const { tx, last } = setup();
    const { rb, calls } = fakeRb({ timeout: 60, autoConfirmAfter: 6 });
    const probe = vi.fn(async () => true);
    tx.start({ title: '锁频', sub: '', rollback: rb, probe });
    await vi.advanceTimersByTimeAsync(5_000);
    expect(probe).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(1_000);
    await flush();
    expect(probe).toHaveBeenCalledTimes(1);
    expect(calls.confirm).toBe(0);
    await vi.advanceTimersByTimeAsync(3_000);
    await flush();
    expect(calls.confirm).toBe(1);
    expect(last()!.phase).toBe('ok');
    expect(last()!.title).toContain('自动保留');
  });

  it('没有 autoConfirmAfter 时默认第 10 秒开始检测', async () => {
    const { tx } = setup();
    const probe = vi.fn(async () => true);
    tx.start({ title: 'a', sub: '', rollback: fakeRb({ timeout: 90 }).rb, probe });
    await vi.advanceTimersByTimeAsync(9_000);
    expect(probe).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(1_000);
    expect(probe).toHaveBeenCalled();
  });

  it('检测失败会清零，一直不通就到点恢复', async () => {
    const { tx, last } = setup();
    const { rb, calls } = fakeRb({ timeout: 20, autoConfirmAfter: 2 });
    let ok = true;
    const probe = vi.fn(async () => { ok = !ok; return ok; });
    tx.start({ title: 'a', sub: '', rollback: rb, probe });
    await vi.advanceTimersByTimeAsync(20_000);
    await flush();
    expect(calls.confirm).toBe(0);
    expect(calls.revert).toBe(1);
    expect(last()!.phase).toBe('rb');
  });

  it('检测抛错当作不通', async () => {
    const { tx } = setup();
    const { rb, calls } = fakeRb({ timeout: 12, autoConfirmAfter: 1 });
    tx.start({ title: 'a', sub: '', rollback: rb, probe: async () => { throw new Error('x'); } });
    await vi.advanceTimersByTimeAsync(12_000);
    await flush();
    expect(calls.confirm).toBe(0);
    expect(calls.revert).toBe(1);
  });

  it('检测中显示 checking', async () => {
    const { tx, views } = setup();
    let release!: (v: boolean) => void;
    tx.start({ title: 'a', sub: '', rollback: fakeRb({ autoConfirmAfter: 1 }).rb, probe: () => new Promise(r => (release = r)) });
    await vi.advanceTimersByTimeAsync(1_000);
    expect(views.some(v => v?.checking)).toBe(true);
    release(false);
  });
});

describe('通知', () => {
  it('开始时发常驻通知（带截止时间），结束时撤掉并报告结果', async () => {
    const { tx, notifier } = setup();
    tx.start({ title: '关闭 5G', sub: '90 秒后恢复', rollback: fakeRb({ timeout: 90 }).rb, keep: true });
    expect(notifier.pending).toHaveBeenCalledWith(expect.objectContaining({ title: '关闭 5G', canKeep: true }), 1_000_000 + 90_000);
    await tx.keep();
    expect(notifier.clear).toHaveBeenCalled();
    expect(notifier.result).toHaveBeenCalledWith('已保留', expect.any(String));
  });

  it('检测状态变化时更新通知', async () => {
    const { tx, notifier } = setup();
    tx.start({ title: 'a', sub: '', rollback: fakeRb({ autoConfirmAfter: 1 }).rb, probe: async () => false });
    await vi.advanceTimersByTimeAsync(1_000);
    await flush();
    expect(notifier.pending.mock.calls.length).toBeGreaterThan(1);
  });
});

describe('App 被杀后重启', () => {
  it('开始时写日志，结束时删掉', async () => {
    const { tx, kv } = setup();
    tx.start({ title: 'a', sub: '', rollback: fakeRb({ revertBy: 'app' }).rb, keep: true, restore: { op: 'ufi.setRat', arg: 'auto' } });
    const j = JSON.parse(kv.getItem('homenet.tx')!);
    expect(j).toMatchObject({ title: 'a', revertBy: 'app', profileId: 'p1', restore: { op: 'ufi.setRat', arg: 'auto' } });
    await tx.keep();
    expect(kv.getItem('homenet.tx')).toBeNull();
  });

  it('写回失败时保留日志，下次启动再问', async () => {
    const { tx, kv } = setup();
    tx.start({ title: 'a', sub: '', rollback: fakeRb({ revert: async () => { throw new Error('x'); } }).rb, restore: { op: 'ufi.setData', arg: true } });
    await tx.revert();
    expect(kv.getItem('homenet.tx')).not.toBeNull();
  });

  it('App 计时的改动：重启后给一个新的倒计时，到点按日志写回旧值', async () => {
    const kv = memKV();
    kv.setItem('homenet.tx', JSON.stringify({ id: 'x', title: 'F50 锁频 n78', revertBy: 'app', deadline: 1_000_000 - 5_000, profileId: 'p1', restore: { op: 'ufi.lockBands', arg: { nr: [], lte: [] } } }));
    const { tx, last } = setup({ kv });
    const run = vi.fn(async () => {});
    expect(tx.recover(run)).toBe(true);
    expect(last()!.title).toContain('F50 锁频 n78');
    expect(last()!.canKeep).toBe(true);
    expect(last()!.left).toBe(30);
    await vi.advanceTimersByTimeAsync(30_000);
    await flush();
    expect(run).toHaveBeenCalledWith({ op: 'ufi.lockBands', arg: { nr: [], lte: [] } });
    expect(kv.getItem('homenet.tx')).toBeNull();
  });

  it('重启后点保留：不写回，删掉日志', async () => {
    const kv = memKV();
    kv.setItem('homenet.tx', JSON.stringify({ id: 'x', title: 't', revertBy: 'app', deadline: 0, profileId: 'p1', restore: { op: 'ufi.setRat', arg: 'sa' } }));
    const { tx } = setup({ kv });
    const run = vi.fn(async () => {});
    tx.recover(run);
    await tx.keep();
    expect(run).not.toHaveBeenCalled();
    expect(kv.getItem('homenet.tx')).toBeNull();
  });

  it('路由器的改动：重启时已过截止时间，只提示路由器已自动恢复', () => {
    const kv = memKV();
    kv.setItem('homenet.tx', JSON.stringify({ id: 'x', title: '关闭 5G', revertBy: 'device', deadline: 1_000_000 - 1, profileId: 'p1' }));
    const { tx, last } = setup({ kv });
    tx.recover(vi.fn());
    expect(last()!.phase).toBe('rb');
    expect(last()!.sub).toContain('关闭 5G');
    expect(kv.getItem('homenet.tx')).toBeNull();
  });

  it('路由器的改动：还没到截止时间，继续倒计时但不能保留（会话已丢）', async () => {
    const kv = memKV();
    kv.setItem('homenet.tx', JSON.stringify({ id: 'x', title: '关闭 5G', revertBy: 'device', deadline: 1_000_000 + 40_000, profileId: 'p1' }));
    const { tx, last } = setup({ kv });
    tx.recover(vi.fn());
    expect(last()!.left).toBe(40);
    expect(last()!.canKeep).toBe(false);
    expect(last()!.canRevert).toBe(false);
    await vi.advanceTimersByTimeAsync(40_000);
    await flush();
    expect(last()!.phase).toBe('rb');
  });

  it('不是当前配置的日志不处理', () => {
    const kv = memKV();
    kv.setItem('homenet.tx', JSON.stringify({ id: 'x', title: 't', revertBy: 'device', deadline: 0, profileId: 'other' }));
    const { tx } = setup({ kv });
    expect(tx.recover(vi.fn())).toBe(false);
    expect(kv.getItem('homenet.tx')).not.toBeNull();
  });

  it('日志损坏时丢掉', () => {
    const kv = memKV();
    kv.setItem('homenet.tx', '{oops');
    const { tx } = setup({ kv });
    expect(tx.recover(vi.fn())).toBe(false);
    expect(kv.getItem('homenet.tx')).toBeNull();
  });

  it('没有写回办法的 App 计时改动：提示手动检查', () => {
    const kv = memKV();
    kv.setItem('homenet.tx', JSON.stringify({ id: 'x', title: '移动数据', revertBy: 'app', deadline: 0, profileId: 'p1' }));
    const { tx, last } = setup({ kv });
    tx.recover(vi.fn());
    expect(last()!.phase).toBe('fail');
    expect(last()!.sub).toContain('手动');
  });
});
