<script lang="ts">
  let { on, onchange, label = '', disabled = false }: { on: boolean; onchange: (on: boolean) => void; label?: string; disabled?: boolean } = $props();
</script>

<span class="sw" class:on class:off={disabled} role="switch" aria-checked={on} aria-label={label} aria-disabled={disabled} tabindex={disabled ? -1 : 0}
  onclick={() => !disabled && onchange(!on)}
  onkeydown={e => !disabled && (e.key === 'Enter' || e.key === ' ') && (e.preventDefault(), onchange(!on))}></span>

<style>
  .sw.off { opacity: .4; cursor: not-allowed; }
</style>
