// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AuctionHouse} from "../src/AuctionHouse.sol";
import {OracleHub} from "../src/OracleHub.sol";
import {SurplusBuffer} from "../src/SurplusBuffer.sol";
import {IPositionLedger} from "../src/interfaces/IPositionLedger.sol";
import {ProtocolDeployer} from "./ProtocolDeployer.sol";

/// @notice Parameters for tests and local chains. Not a recommendation for anything real.
library LocalConfig {
    uint80 internal constant FEE_2_PCT = 627_937_192_491_029_810; // 2% a year
    uint80 internal constant FEE_4_PCT = 1_243_680_656_318_820_313; // 4% a year

    struct Tokens {
        address weth;
        address wbtc;
        address usdc;
        address wethFeed;
        address wbtcFeed;
        address usdcFeed;
        address wethFallback;
    }

    function params(Tokens memory t, address admin, address governor, address guardian, address treasury)
        internal
        pure
        returns (ProtocolDeployer.Params memory p)
    {
        p.admin = admin;
        p.governor = governor;
        p.guardian = guardian;
        p.adminDelay = 5 days;
        p.governorDelay = 2 days;
        p.globalDebtCeiling = 50_000_000e18;
        p.distribution = SurplusBuffer.DistributionConfig({
            treasury: treasury, savingsShareBps: 8000, target: 10_000e18, minDistribution: 100e18
        });

        p.peg = ProtocolDeployer.PegParams({
            asset: t.usdc,
            feed: OracleHub.FeedConfig(t.usdcFeed, 1 days, address(0), 0, 0.5e18, 1.5e18),
            feeInBps: 10,
            feeOutBps: 10,
            ceiling: 10_000_000e18,
            minAssetPrice: 0.995e18
        });

        p.markets = new ProtocolDeployer.MarketParams[](2);
        p.markets[0] = ProtocolDeployer.MarketParams({
            collateral: t.weth,
            feed: OracleHub.FeedConfig(t.wethFeed, 1 hours, t.wethFallback, 1 days, 10e18, 100_000e18),
            market: IPositionLedger.MarketConfig({
                borrowLtvBps: 7500,
                liquidationLtvBps: 8000,
                penaltyBps: 1000,
                feePerSecond: FEE_2_PCT,
                debtCeiling: 20_000_000e18,
                minDebt: 500e18,
                maxAuctionDebt: 2_000_000e18
            }),
            auction: AuctionHouse.AuctionConfig(11_000, 5000, 1000, 2 hours)
        });
        p.markets[1] = ProtocolDeployer.MarketParams({
            collateral: t.wbtc,
            feed: OracleHub.FeedConfig(t.wbtcFeed, 1 hours, address(0), 0, 100e18, 10_000_000e18),
            market: IPositionLedger.MarketConfig({
                borrowLtvBps: 6500,
                liquidationLtvBps: 7200,
                penaltyBps: 1200,
                feePerSecond: FEE_4_PCT,
                debtCeiling: 10_000_000e18,
                minDebt: 1000e18,
                maxAuctionDebt: 1_000_000e18
            }),
            auction: AuctionHouse.AuctionConfig(11_500, 5000, 1000, 3 hours)
        });
    }
}
