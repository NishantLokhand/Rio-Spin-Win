// Local Version 10 distribution prototype. Percentages are based on the
// all-five starting mix and cost-aware rebalancing for the inventory in hand.
export const VERSION10_TARGET_AVG_COST = 78.75;

export const VERSION10_PRIZES = [
  { code: 'SNACK5', label: '₹5 Snacks', unitCost: 5, basePct: 5 },
  { code: 'SNACK10', label: '₹10 Snacks', unitCost: 10, basePct: 15 },
  { code: 'SHADES', label: 'Rio Shades', unitCost: 100, basePct: 35 },
  { code: 'RIODARE', label: 'Rio Dare Cards', unitCost: 40, basePct: 30 },
  { code: 'SPEAKER', label: 'Speakers', unitCost: 200, basePct: 15 },
];

const EPSILON = 1e-9;

/**
 * Return a normalized, stock-gated target mix. The all-five mix has an
 * expected cost of ₹78.75. When a subset's base-weighted cost is higher, the
 * mix is blended toward its cheapest available prize until it reaches the
 * target. If even the cheapest available prize costs more than the target,
 * preserve all available prizes' base proportions and mark the case as
 * unavoidable; the live allocator must still award an in-stock prize.
 */
export function buildVersion10Mix(availableCodes, prizes = VERSION10_PRIZES) {
  const available = new Set(availableCodes);
  const rows = prizes.filter((prize) => available.has(prize.code));
  if (rows.length === 0) return { rows: [], expectedCost: 0, forcedOverTarget: false };

  // Preserve the requested 65:25 snack-only ratio when those are the only
  // available prize types; the omitted 10 points are proportionally restored.
  const snackOnly = rows.length === 2 && rows.some((row) => row.code === 'SNACK5')
    && rows.some((row) => row.code === 'SNACK10');
  const baseWeights = snackOnly
    ? rows.map((row) => ({ ...row, basePct: row.code === 'SNACK5' ? 65 : 25 }))
    : rows;
  const baseTotal = baseWeights.reduce((sum, row) => sum + row.basePct, 0);
  const base = baseWeights.map((row) => ({ ...row, pct: (row.basePct / baseTotal) * 100 }));
  const expectedBase = base.reduce((sum, row) => sum + row.pct * row.unitCost / 100, 0);
  if (rows.length === 1 || expectedBase <= VERSION10_TARGET_AVG_COST + EPSILON) {
    return { rows: base, expectedCost: expectedBase, forcedOverTarget: expectedBase > VERSION10_TARGET_AVG_COST + EPSILON };
  }

  const cheapest = Math.min(...rows.map((row) => row.unitCost));
  if (cheapest >= VERSION10_TARGET_AVG_COST) {
    return { rows: base, expectedCost: expectedBase, forcedOverTarget: true };
  }

  // Blend the base weights with 100% of the cheapest available item. This
  // preserves every available prize's positive chance while meeting the
  // cost target wherever the available inventory makes that possible.
  const keepBase = (VERSION10_TARGET_AVG_COST - cheapest) / (expectedBase - cheapest);
  const lowestCode = rows.find((row) => row.unitCost === cheapest).code;
  const mixed = base.map((row) => ({
    ...row,
    pct: row.pct * keepBase + (row.code === lowestCode ? 100 * (1 - keepBase) : 0),
  }));
  const expectedCost = mixed.reduce((sum, row) => sum + row.pct * row.unitCost / 100, 0);
  return { rows: mixed, expectedCost, forcedOverTarget: false };
}
