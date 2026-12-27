# Parameters

Percentages are in basis points, amounts and prices have 18 decimals.

## Markets (`PositionLedger.listMarket`, `setMarketConfig`)

| Name                | Meaning                                                                             |
| ------------------- | ----------------------------------------------------------------------------------- |
| `borrowLtvBps`      | Highest debt to collateral value after borrowing or withdrawing                     |
| `liquidationLtvBps` | Above this the position can be liquidated. Has to be higher than `borrowLtvBps`     |
| `penaltyBps`        | Added to the debt in an auction. `liquidationLtvBps * (1 + penalty)` stays below 100% |
| `feePerSecond`      | Stability fee, compounding, 27 decimals. At most 100% a year                        |
| `debtCeiling`       | Most debt the market can have after a borrow                                        |
| `minDebt`           | A position owes nothing or at least this. Also the smallest remainder in an auction |
| `maxAuctionDebt`    | How much principal can be in auction at once                                        |

Changes apply to existing positions too. Lowering `liquidationLtvBps` can make positions liquidatable the moment it is
executed, which is what the governor's delay is for.

`globalDebtCeiling` limits all markets together.

## Auctions (`AuctionHouse.setAuctionConfig`)

| Name             | Meaning                                                    |
| ---------------- | ---------------------------------------------------------- |
| `startBps`       | Starting price relative to the oracle price, at least 100% |
| `endBps`         | Price at the end                                           |
| `duration`       | 10 minutes to 2 days                                       |
| `keeperShareBps` | Part of the collected penalty paid to the liquidator       |

A market without an auction config cannot be liquidated, so set this before listing.

## Feeds (`OracleHub.setFeed`)

A feed is ignored when it reverts, when its answer is older than the heartbeat, or when it is outside
`minPrice`..`maxPrice`. Then the fallback is read. If that fails too, borrowing, withdrawing from a position with debt
and liquidating revert until a price is back.

Set the heartbeat a little above the one the feed operator publishes.

## Surplus (`SurplusBuffer.setDistributionConfig`)

| Name              | Meaning                                            |
| ----------------- | -------------------------------------------------- |
| `target`          | Stays in the buffer to absorb losses               |
| `minDistribution` | Smallest excess that can be distributed            |
| `savingsShareBps` | Part of the excess for savers. The treasury gets the rest |

## Peg module (`PegModule.setParams`)

`feeInBps`, `feeOutBps` (at most 1%), `ceiling`, and `minAssetPrice`, below which the module stops buying the reserve
asset. Selling it back always works while there is a reserve.

## Collateral that does not work

Tokens that take a fee on transfer, rebase, or have fewer than 6 or more than 18 decimals.
