import type { FeeRule } from './types';

/**
 * Estimate only. The database makes the real decision when the order is placed.
 * Institution-specific steps replace the default steps for that zone.
 */
export function estimateDeliveryFee(rules: FeeRule[], institutionId: string, zone: string, netKobo: number): number | null {
  const active = rules.filter((r) => r.is_active && r.zone === zone);
  const own = active.filter((r) => r.institution_id === institutionId);
  const pool = own.length > 0 ? own : active.filter((r) => r.institution_id === null);
  const step = pool.filter((r) => r.min_subtotal_kobo <= netKobo).sort((a, b) => b.min_subtotal_kobo - a.min_subtotal_kobo)[0];
  return step ? step.fee_kobo : null;
}
