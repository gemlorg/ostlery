import { parseAbi } from 'viem';

// Only what the keeper calls. Keep in sync with packages/core and packages/periphery.

export const ledgerAbi = parseAbi([
  'function positionCount() view returns (uint256)',
  'function minDebtOf(address collateral) view returns (uint256)',
  'function liquidate(uint256 positionId) returns (uint256 auctionId)',
  'error PositionHealthy(uint256 positionId)',
  'error AuctionCapacityReached(address collateral)',
]);

export const auctionHouseAbi = parseAbi([
  'function auctionCount() view returns (uint256)',
  'function restart(uint256 auctionId)',
  'function take(uint256 auctionId, uint256 maxLot, uint256 maxPrice, address to, bytes data) returns (uint256 slice, uint256 cost)',
  'error AuctionNotFound(uint256 auctionId)',
  'error AuctionStale(uint256 auctionId)',
  'error AuctionNotStale(uint256 auctionId)',
  'error PriceAboveMax(uint256 price, uint256 maxPrice)',
  'error NothingToTake()',
  'error RemainderTooSmall()',
  'error EnforcedPause()',
]);

export const bufferAbi = parseAbi([
  'function badDebt() view returns (uint256)',
  'function settle() returns (uint256 settled)',
  'function distribute() returns (uint256 toSavings, uint256 toTreasury)',
  'error BadDebtOutstanding(uint256 badDebt)',
  'error BelowMinDistribution()',
  'error StreamActive()',
  'error NoSavers()',
]);

export const oracleAbi = parseAbi([
  'function price(address asset) view returns (uint256)',
  'error PriceUnavailable(address asset)',
]);

export const erc20Abi = parseAbi(['function balanceOf(address account) view returns (uint256)']);

export const lensAbi = parseAbi([
  'struct PositionView { uint256 id; address owner; address collateral; uint256 collateralAmount; uint256 debt; uint256 ltvBps; bool liquidatable; }',
  'struct AuctionView { uint256 id; address collateral; uint256 lot; uint256 owed; uint256 price; uint256 unit; bool stale; }',
  'function positions(uint256 from, uint256 to) view returns (PositionView[])',
  'function openAuctions(uint256 from, uint256 to) view returns (AuctionView[])',
]);
