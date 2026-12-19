/*
 * 首页卡片拖动。长按卡片（或按住右上角的手柄）拎起来：原位留一个淡影，跟着手指走的是它的克隆。
 * 手机上长按之后不能再让页面滚动，所以要用非 passive 的 touchmove 拦住，光靠 pointer 事件拦不了。
 */
import type { Attachment } from 'svelte/attachments';
import { dropSide, moveCard, type HomeCard } from '../lib/layout';
import { haptic } from '../lib/native';

const HOLD = 420, HOLD_EDIT = 160, SLOP = 10, EDGE = 90, SETTLE = 220;

export class Reorder {
  order = $state.raw<HomeCard[]>([]);
  dragging = $state<HomeCard | null>(null);
  #ghost: HTMLElement | null = null;

  constructor(order: HomeCard[], private editing: () => boolean, private onstart: () => void, private ondrop: (o: HomeCard[]) => void) {
    this.order = order;
  }

  attach: Attachment<HTMLElement> = root => {
    let timer: ReturnType<typeof setTimeout> | undefined, raf = 0, lockUntil = 0;
    let id = -1, x0 = 0, y0 = 0, x = 0, y = 0, gx = 0, gy = 0, scale = 1;
    const cardOf = (t: EventTarget | null) => (t as Element | null)?.closest<HTMLElement>('.hm') ?? null;
    const el = (k: HomeCard) => root.querySelector<HTMLElement>(`.hm[data-k="${k}"]`);

    const place = () => { if (this.#ghost) { this.#ghost.style.left = `${gx + (x - x0) / scale}px`; this.#ghost.style.top = `${gy + (y - y0) / scale}px`; } };

    const lift = (card: HTMLElement) => {
      this.onstart();
      const r = card.getBoundingClientRect();
      const g = card.cloneNode(true) as HTMLElement;
      g.className = 'hm ghost';
      g.setAttribute('aria-hidden', 'true');
      Object.assign(g.style, { left: `${r.left}px`, top: `${r.top}px`, width: `${r.width}px`, height: `${r.height}px` });
      document.body.append(g);
      // 大屏会整页 zoom：量一下实际画出来的大小，换算成样式里的像素
      const m = g.getBoundingClientRect();
      scale = m.width / r.width || 1;
      gx = r.left / scale; gy = r.top / scale;
      g.style.width = `${r.width / scale}px`; g.style.height = `${r.height / scale}px`;
      this.#ghost = g;
      x0 = x; y0 = y;
      place();
      this.dragging = card.dataset.k as HomeCard;
      try { root.setPointerCapture(id); } catch { /* 手指已经抬起 */ }
      haptic.tick();
      raf = requestAnimationFrame(auto);
    };

    const hit = () => {
      const k = this.dragging;
      if (!k || performance.now() < lockUntil) return;
      // 顶上的提示条会盖住卡片，要往下找一层
      const t = cardOf(document.elementsFromPoint(x, y).find(n => n.closest('.hm')) ?? null), from = el(k);
      const tk = t?.dataset.k as HomeCard | undefined;
      if (!t || !from || !tk || tk === k || !root.contains(t)) return;
      const side = dropSide(this.order.indexOf(k) < this.order.indexOf(tk), from.getBoundingClientRect(), t.getBoundingClientRect(), x, y);
      if (!side) return;
      this.order = moveCard(this.order, k, tk, side === 'after');
      // 等位移动画走完再判断，动画途中量到的位置不准
      lockUntil = performance.now() + SETTLE;
    };

    /** 拖到屏幕上下边缘时自动滚动 */
    const auto = () => {
      if (!this.dragging) return;
      const d = y < EDGE ? y - EDGE : y > innerHeight - EDGE ? y - innerHeight + EDGE : 0;
      if (d) scrollBy(0, d / 8);
      hit();
      raf = requestAnimationFrame(auto);
    };

    const end = () => {
      clearTimeout(timer);
      id = -1;
      if (!this.dragging) return;
      cancelAnimationFrame(raf);
      this.#ghost?.remove();
      this.#ghost = null;
      this.dragging = null;
      haptic.tick();
      this.ondrop(this.order);
    };

    const down = (e: PointerEvent) => {
      const card = cardOf(e.target);
      if (!card || id !== -1 || e.button) return;
      id = e.pointerId; x = x0 = e.clientX; y = y0 = e.clientY;
      const grip = !!(e.target as Element).closest('.grip');
      timer = setTimeout(() => lift(card), grip ? 0 : this.editing() ? HOLD_EDIT : HOLD);
    };
    const move = (e: PointerEvent) => {
      if (e.pointerId !== id) return;
      x = e.clientX; y = e.clientY;
      if (this.dragging) { place(); return; }
      // 还没拎起来就动了：是在滚动或者横滑场景
      if (Math.hypot(x - x0, y - y0) > SLOP) { clearTimeout(timer); id = -1; }
    };
    const up = (e: PointerEvent) => { if (e.pointerId === id) end(); };
    const touch = (e: TouchEvent) => { if (this.dragging) e.preventDefault(); };
    const menu = (e: Event) => { if (id !== -1 || this.editing()) e.preventDefault(); };
    // 布局模式下点卡片不触发原来的功能
    const click = (e: Event) => { if (this.editing() && cardOf(e.target)) { e.preventDefault(); e.stopPropagation(); } };

    root.addEventListener('pointerdown', down);
    root.addEventListener('pointermove', move);
    root.addEventListener('pointerup', up);
    root.addEventListener('pointercancel', up);
    root.addEventListener('touchmove', touch, { passive: false });
    root.addEventListener('contextmenu', menu);
    root.addEventListener('click', click, true);
    return () => {
      end();
      root.removeEventListener('pointerdown', down);
      root.removeEventListener('pointermove', move);
      root.removeEventListener('pointerup', up);
      root.removeEventListener('pointercancel', up);
      root.removeEventListener('touchmove', touch);
      root.removeEventListener('contextmenu', menu);
      root.removeEventListener('click', click, true);
    };
  };

  /** 键盘：手柄上按方向键 */
  nudge(k: HomeCard, shown: HomeCard[], dir: -1 | 1) {
    const t = shown[shown.indexOf(k) + dir];
    if (!t) return;
    this.order = moveCard(this.order, k, t, dir > 0);
    this.ondrop(this.order);
  }
}
