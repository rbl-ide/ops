import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

export async function resolve(specifier, context, nextResolve) {
  if (specifier === 'vscode') {
    return { url: new URL('./mock-vscode.mjs', import.meta.url).href, shortCircuit: true };
  }
  if (specifier === 'vscode-mock') {
    return { url: new URL('./mock-vscode.mjs', import.meta.url).href, shortCircuit: true };
  }
  if (specifier === 'vscode-languageclient/node') {
    return { url: new URL('./mock-languageclient.mjs', import.meta.url).href, shortCircuit: true };
  }
  // Help node resolve extension-less TS imports from src during tests.
  if ((specifier.startsWith('./') || specifier.startsWith('../')) && !specifier.endsWith('.ts') && !specifier.endsWith('.js') && !specifier.endsWith('.mjs')) {
    try {
      const resolved = await nextResolve(specifier, context);
      return resolved;
    } catch (err) {
      if (context.parentURL) {
        const parentPath = fileURLToPath(context.parentURL);
        const base = new URL(specifier, context.parentURL);
        const ts = new URL(specifier + '.ts', context.parentURL);
        try {
          // Only use .ts fallback when target exists
          const tsPath = fileURLToPath(ts);
          if (existsSync(tsPath)) return { url: ts.href, shortCircuit: true };
        } catch {}
      }
      throw err;
    }
  }
  return nextResolve(specifier, context);
}
