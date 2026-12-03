export interface Collectible {
  id: string;
  name: string;
  description: string;
  image_url: string;
  rarity: 'common' | 'uncommon' | 'rare' | 'legendary';
  type: 'food' | 'useless' | 'gear' | 'cupon' | 'limited';
  // Not guaranteed to be selected everywhere. is_active !== true means an event / limited-edition item.
  is_active?: boolean | null;
}

export interface InventoryItem {
  collectible: Collectible;
  quantity: number;
  acquiredAt: Date;
}

export interface PlayerStats {
  level: number;
  xp: number;
  xpNeeded: number;
}

export interface RedeemCodeResponse {
  success: boolean;
  error?: string;
  reward_amount?: number;
}
