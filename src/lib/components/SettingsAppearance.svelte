<script lang="ts">
  // Settings › Preferences › Appearance.
  import Monitor from '@lucide/svelte/icons/monitor';
  import Sun     from '@lucide/svelte/icons/sun';
  import Moon    from '@lucide/svelte/icons/moon';
  import type { ThemeSetting } from '#lib/settings-page-state.svelte.js';
  import { theme } from '#lib/theme-state.svelte.js';

  let { setting }: { setting: ThemeSetting } = $props();

  const themeOptions = [
    { mode: 'system', label: 'System', icon: Monitor },
    { mode: 'light',  label: 'Light',  icon: Sun },
    { mode: 'dark',   label: 'Dark',   icon: Moon },
  ] as const;
</script>

<section class="panel-card space-y-4">
  <div>
    <h2 class="panel-title">Appearance</h2>
    <p class="panel-copy">Choose a theme. System follows your macOS appearance.</p>
  </div>

  <div class="segmented" role="radiogroup" aria-label="Theme">
    {#each themeOptions as option (option.mode)}
      <label class="segmented-option" class:segmented-option-active={theme.mode === option.mode}>
        <input
          class="sr-only"
          type="radio"
          name="theme"
          value={option.mode}
          checked={theme.mode === option.mode}
          onchange={() => setting.choose(option.mode)}
        />
        <option.icon size={16} />
        {option.label}
      </label>
    {/each}
  </div>

  {#if setting.error}
    <p class="form-error">{setting.error}</p>
  {/if}
</section>
