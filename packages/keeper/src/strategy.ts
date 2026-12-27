import type { Address } from 'viem';

const BPS = 10_000n;

export interface PositionView {
  id: bigint;
  owner: Address;
  collateral: Address;
  collateralAmount: bigint;
  debt: bigint;
  ltvBps: bigint;
  liquidatable: boolean;
}

export interface AuctionView {
  id: bigint;
  collateral: Address;
  lot: bigint;
  owed: bigint;
  price: bigint;
  unit: bigint;
  stale: boolean;
}

export interface TakeInputs {
  auction: AuctionView;
  /** Oracle price of the collateral, 18 decimals. */
  marketPrice: bigint;
  /** OSTD the keeper can spend. */
  balance: bigint;
  /** Smallest remainder the auction house accepts, in OSTD. */
  minDebt: bigint;
  /** How far below the market the asking price has to be. */
  minDiscountBps: bigint;
}

const min = (...values: bigint[]) => values.reduce((a, b) => (a < b ? a : b));
const divUp = (a: bigint, b: bigint) => (a + b - 1n) / b;

/** Largest debt first, since auction capacity is limited. */
export function pickLiquidations(positions: readonly PositionView[]): PositionView[] {
  return positions
    .filter((p) => p.liquidatable)
    .sort((a, b) => (a.debt === b.debt ? 0 : a.debt > b.debt ? -1 : 1));
}

/** How much of the lot to ask for, or null when the auction is not worth taking yet. */
export function planTake({
  auction,
  marketPrice,
  balance,
  minDebt,
  minDiscountBps,
}: TakeInputs): bigint | null {
  const { lot, owed, price, unit } = auction;
  if (auction.stale || price === 0n) return null;
  if (price * BPS > marketPrice * (BPS - minDiscountBps)) return null;

  const fullCost = min(owed, divUp(lot * price, unit));
  if (balance >= fullCost) return lot;

  // Partial take: both the debt and the collateral left behind have to stay above the minimum.
  if (owed <= minDebt) return null;
  const lotToLeave = divUp(minDebt * unit, price);
  if (lot <= lotToLeave) return null;
  const slice = min((balance * unit) / price, ((owed - minDebt) * unit) / price, lot - lotToLeave);
  return slice > 0n ? slice : null;
}
