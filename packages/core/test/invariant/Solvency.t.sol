// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IPositionLedger} from "../../src/interfaces/IPositionLedger.sol";
import {PegModule} from "../../src/PegModule.sol";
import {BaseTest} from "../utils/BaseTest.sol";
import {Handler} from "./Handler.sol";

contract SolvencyInvariantTest is BaseTest {
    function setUp() public override {
        super.setUp();
        _governorCall(address(peg), abi.encodeCall(PegModule.setParams, (10, 10, 1e30, 0.995e18)));
        Handler handler = new Handler(ledger, auctionHouse, buffer, peg, weth, usdc, wethFeed, usdcFeed);
        targetContract(address(handler));
    }

    function invariant_SupplyIsBacked() public view {
        _assertSupplyBacked();
        assertEq(usdc.balanceOf(address(peg)) * 1e12, peg.outstanding());
    }

    function invariant_PositionsAddUp() public view {
        IPositionLedger.Market memory market = ledger.getMarket(address(weth));
        uint256 collateral;
        uint256 shares;
        for (uint256 id = 1; id <= ledger.positionCount(); ++id) {
            IPositionLedger.Position memory position = ledger.getPosition(id);
            collateral += position.collateralAmount;
            shares += position.debtShares;
        }
        assertEq(collateral, market.totalCollateral);
        assertEq(shares, market.totalShares);
        assertEq(weth.balanceOf(address(ledger)), collateral);
    }

    function invariant_AuctionHouseHoldsItsLots() public view {
        uint256 lots;
        uint256 principal;
        for (uint256 id = 1; id <= auctionHouse.auctionCount(); ++id) {
            lots += auctionHouse.getAuction(id).lot;
            principal += auctionHouse.getAuction(id).principal;
        }
        assertEq(weth.balanceOf(address(auctionHouse)), lots);
        assertEq(auctionHouse.totalPrincipalInAuction(), principal);
    }

    // TODO: savings vault and the WBTC market are not in the handler yet
}
