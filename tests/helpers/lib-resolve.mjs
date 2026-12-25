// Lets node:test import app modules the way Vite does. Import this first.
// - `#lib/x.js` is really `x.ts`.
// - @shopify/lang-jsonc imports its own files without an extension (`./parser`).
import { registerHooks } from 'node:module';

registerHooks({
	resolve(specifier, context, nextResolve) {
		if (specifier.startsWith('./') && context.parentURL?.includes('/@shopify/lang-jsonc/')) return nextResolve(specifier + '.js', context);
		if (!specifier.startsWith('#lib/') || !specifier.endsWith('.js')) return nextResolve(specifier, context);
		try {
			return nextResolve(specifier, context);
		} catch {
			return nextResolve(specifier.slice(0, -'.js'.length) + '.ts', context);
		}
	}
});
