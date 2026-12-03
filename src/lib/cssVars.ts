import type { CSSProperties } from 'react';

/** Typed helper for inline CSS custom properties, e.g. style={cssVars({ '--rc': '#fff' })}. */
export function cssVars(vars: Record<string, string>): CSSProperties {
  return vars as unknown as CSSProperties;
}
