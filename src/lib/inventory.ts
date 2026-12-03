import { InventoryItem } from '../types';

/** The live DB can contain duplicate (player_id, collectible_id) rows. Merge them by summing
 *  quantity (keeping the newest acquiredAt) so the UI only ever sees one entry per collectible. */
export function mergeInventory(items: InventoryItem[]): InventoryItem[] {
  const byId = new Map<string, InventoryItem>();
  for (const item of items) {
    if (!item.collectible) continue;
    const id = item.collectible.id;
    const prev = byId.get(id);
    if (!prev) {
      byId.set(id, { ...item, quantity: Number(item.quantity) || 0 });
    } else {
      const a = prev.acquiredAt.getTime() || 0;
      const b = item.acquiredAt.getTime() || 0;
      byId.set(id, {
        collectible: prev.collectible,
        quantity: prev.quantity + (Number(item.quantity) || 0),
        acquiredAt: b > a ? item.acquiredAt : prev.acquiredAt,
      });
    }
  }
  return Array.from(byId.values());
}
