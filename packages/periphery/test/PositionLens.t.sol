// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BaseTest} from "@ostlery/core-test/utils/BaseTest.sol";
import {PositionLens} from "../src/PositionLens.sol";

contract PositionLensTest is BaseTest {
    PositionLens internal lens;

    function setUp() public override {
        super.setUp();
        lens = new PositionLens(ledger, auctionHouse);
    }

    function test_Positions() public {
        _open(alice, weth, 10e18, 10_000e18);
        _open(bob, wbtc, 1e8, 0);
        PositionLens.PositionView[] memory views = lens.positions(0, 100);
        assertEq(views.length, 2);
        assertEq(views[0].ltvBps, 5000);
        assertFalse(views[0].liquidatable);
        assertEq(views[1].owner, bob);
        assertEq(views[1].ltvBps, 0);

        wethFeed.set(1000e8);
        assertTrue(lens.position(1).liquidatable);
        wethFeed.setBroken(true);
        wethFallback.setBroken(true);
        assertEq(lens.position(1).ltvBps, type(uint256).max);
        assertFalse(lens.position(1).liquidatable);
    }

    function test_OpenAuctionsSkipsClosed() public {
        _open(alice, weth, 10e18, 14_000e18);
        _open(bob, weth, 10e18, 14_000e18);
        wethFeed.set(1700e8);
        ledger.liquidate(1);
        ledger.liquidate(2);
        _fund(keeper, 20_000e18);
        vm.prank(keeper);
        auctionHouse.take(1, 10e18, 2000e18, keeper, "");

        PositionLens.AuctionView[] memory views = lens.openAuctions(0, 100);
        assertEq(views.length, 1);
        assertEq(views[0].id, 2);
        assertEq(views[0].owed, 15_400e18);
        assertEq(lens.openAuctions(3, 10).length, 0);
    }
}
