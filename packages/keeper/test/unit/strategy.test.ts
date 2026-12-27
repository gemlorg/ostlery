import { describe, expect, it } from 'vitest';
import {
  type AuctionView,
  type PositionView,
  pickLiquidations,
  planTake,
} from '../../src/strategy.ts';

const e18 = 10n ** 18n;
const WETH = '0x0000000000000000000000000000000000000001' as const;

function auction(overrides: Partial<AuctionView> = {}): AuctionView {
  return {
    id: 1n,
    collateral: WETH,
    lot: 10n * e18,
    owed: 15_400n * e18,
    price: 1_600n * e18,
    unit: e18,
    stale: false,
    ...overrides,
  };
}

const inputs = {
  marketPrice: 1_700n * e18,
  balance: 100_000n * e18,
  minDebt: 500n * e18,
  minDiscountBps: 200n,
};

describe('pickLiquidations', () => {
  it('keeps liquidatable positions, largest debt first', () => {
    const position = (id: bigint, debt: bigint, liquidatable: boolean): PositionView => ({
      id,
      debt,
      liquidatable,
      owner: WETH,
      collateral: WETH,
      collateralAmount: 1n,
      ltvBps: 9_000n,
    });
    const picked = pickLiquidations([
      position(1n, 10n, true),
      position(2n, 99n, false),
      position(3n, 30n, true),
    ]);
    expect(picked.map((p) => p.id)).toEqual([3n, 1n]);
  });
});

describe('planTake', () => {
  it('takes the whole lot when it can afford it', () => {
    expect(planTake({ ...inputs, auction: auction() })).toBe(10n * e18);
  });

  it('waits until the price is far enough below the market', () => {
    expect(planTake({ ...inputs, auction: auction({ price: 1_667n * e18 }) })).toBeNull();
    expect(planTake({ ...inputs, auction: auction({ price: 1_666n * e18 }) })).toBe(10n * e18);
  });

  it('leaves stale auctions alone', () => {
    expect(planTake({ ...inputs, auction: auction({ stale: true }) })).toBeNull();
  });

  it('spends the balance on a part of the lot', () => {
    expect(planTake({ ...inputs, balance: 8_000n * e18, auction: auction() })).toBe(5n * e18);
  });

  it('never leaves less than the minimum behind', () => {
    for (let balance = 500n; balance < 15_400n; balance += 37n) {
      const a = auction({ price: 1_234_567_890_123_456_789_012n });
      const slice = planTake({ ...inputs, balance: balance * e18, auction: a });
      if (slice === null || slice === a.lot) continue;
      const cost = (slice * a.price + a.unit - 1n) / a.unit;
      expect(cost).toBeLessThanOrEqual(balance * e18);
      expect(a.owed - cost).toBeGreaterThanOrEqual(inputs.minDebt);
      expect(((a.lot - slice) * a.price) / a.unit).toBeGreaterThanOrEqual(inputs.minDebt);
    }
  });

  it('gives up when a partial take is impossible', () => {
    const small = auction({ owed: 600n * e18, lot: e18 / 4n });
    expect(planTake({ ...inputs, balance: 100n * e18, auction: small })).toBeNull();
  });
});
