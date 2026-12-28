<script lang="ts">
  // Settings › Developer Tools (development builds only).
  import type { DemoSeed } from '#lib/settings-page-state.svelte.js';

  let { seed }: { seed: DemoSeed } = $props();
</script>

<section class="panel-card space-y-4 border-dashed border-amber-400/50">
  <div>
    <h2 class="panel-title text-amber-600 dark:text-amber-400">🛠 Developer Tools</h2>
    <p class="panel-copy">These tools are only available in development mode and are excluded from production builds.</p>
  </div>

  <div>
    <h3 class="text-sm font-semibold text-slate-700 dark:text-neutral-300 mb-1">Seed Demo Data</h3>
    <p class="text-sm text-slate-500 dark:text-neutral-400 mb-3">Inserts demo customers, projects, issues, and time entries if the database is empty.</p>
    <div class="flex items-center gap-3">
      <button
        class="btn-primary bg-amber-600 hover:bg-amber-500"
        onclick={seed.run}
        disabled={seed.state === 'seeding'}
      >
        {seed.state === 'seeding' ? 'Seeding…' : 'Seed Demo Data'}
      </button>
      {#if seed.state === 'success'}
        <span class="text-sm text-green-600 dark:text-green-400">✓ Database seeded successfully</span>
      {/if}
      {#if seed.state === 'error'}
        <span class="text-sm text-red-500 dark:text-red-400">✗ {seed.error}</span>
      {/if}
    </div>
  </div>
</section>
