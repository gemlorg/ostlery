# How Ostlery fits together

## The pieces

```
              borrow / repay                 liquidate
   user ───────────────────► PositionLedger ───────────► AuctionHouse ◄──── buyers
                               │        ▲                  │      │
                   fees        │        └── leftover ──────┘      │ penalty, bad debt
                               ▼            collateral            ▼
   user ───► PegModule ─────────────────────────────────► SurplusBuffer
             (USDC 1:1)       fees                           │        │
                                                     savings │        │ rest
                                                             ▼        ▼
                                                      SavingsVault  treasury
```

- **OstleryDollar** is the token. Only the ledger, the auction house and the peg module can mint. Those three and the
  surplus buffer can burn.
- **PositionLedger** holds collateral and tracks debt. Each position is an ERC-721 token with one kind of collateral.
  Whoever owns or is approved for the token manages the position. `MarketRegistry` is its base contract, with
  the per-collateral parameters and fee accrual.
- **AuctionHouse** sells collateral from liquidated positions.
- **SurplusBuffer** receives all income and all losses.
- **SavingsVault** is an ERC-4626 vault that pays savers out of surplus.
- **PegModule** swaps a reserve stablecoin for OSTD and back.
- **OracleHub** turns Chainlink-style feeds into 18-decimal dollar prices.

## Where OSTD comes from

Every OSTD in circulation has one of four things behind it:

```
totalSupply = ledger.globalDebt
            + auctionHouse.totalPrincipalInAuction
            + buffer.badDebt
            + peg.outstanding
```

This holds exactly, to the wei, after every transaction. Debt is kept as an amount plus shares. A fee raises the
amount and mints the same number of OSTD to the buffer, so fees are income as soon as they accrue, before anybody pays
them.

## Liquidation

A position can be liquidated when its debt is above `liquidationLtvBps` of its collateral value. Anyone can call
`liquidate`. The debt and the collateral move to an auction together with a penalty, and the fee stops. When too much is
being auctioned already (`maxAuctionDebt`), only a part of the position moves.

The price starts above the oracle price and falls in a straight line. Buyers can take a part, as long as neither the
debt nor the collateral left behind drops below the market's minimum debt. OSTD paid covers principal first and
penalty second. The caller of `liquidate` gets a share of the penalty that was collected, 5% by default.

If debt and penalty are covered, the rest of the collateral goes back to the position. If the collateral runs out
first, the missing principal becomes bad debt in the buffer. The buffer burns its own OSTD against bad debt before
anything is distributed.

An auction that ran its full time has to be restarted from a fresh price. So does any auction that was open during a
pause, because its price kept falling while nobody could buy.

## Savings

`distribute` sends what the buffer holds above its target to savers and the treasury. The savers' part is released
over a week. Streams cannot overlap, so distributions happen at most once a week.

Savings used to be `SimpleSavings`, which paid a fixed rate out of a pot. It is still in `src/deprecated`.

## Who can do what

All permissions live in one OpenZeppelin `AccessManager`.

| Role     | Delay  | Can                                                                      |
| -------- | ------ | ------------------------------------------------------------------------ |
| admin    | 5 days | grant roles, change the wiring                                           |
| governor | 2 days | list markets, change parameters and feeds, unpause                       |
| guardian | none   | pause borrowing, auctions and the peg module, cancel governor operations |

The delays are the ones from the local config.

Pausing auctions also stops new liquidations. Repaying, adding collateral and withdrawing cannot be paused.
