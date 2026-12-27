// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PegModule} from "../../src/PegModule.sol";
import {BaseTest} from "../utils/BaseTest.sol";

contract PegModuleTest is BaseTest {
    function setUp() public override {
        super.setUp();
        usdc.mint(alice, 1_000_000e6);
        vm.prank(alice);
        usdc.approve(address(peg), type(uint256).max);
    }

    function testSwapInAndOut() public {
        vm.startPrank(alice);
        uint256 out = peg.swapIn(1000e6, alice);
        assertEq(out, 999e18);
        assertEq(ostd.balanceOf(alice), 999e18);
        assertEq(peg.outstanding(), 1000e18);

        uint256 cost = peg.swapOut(500e6, alice);
        assertEq(cost, 500.5e18);
        assertEq(peg.outstanding(), 500e18);
        assertEq(usdc.balanceOf(address(peg)), 500e6);
        vm.stopPrank();
        _assertSupplyBacked();
    }

    function testSwapInClosesOnDepeg() public {
        usdcFeed.set(0.994e8);
        vm.prank(alice);
        vm.expectRevert("PegModule/asset-depegged");
        peg.swapIn(1000e6, alice);
    }

    function testCeiling() public {
        _governorCall(address(peg), abi.encodeCall(PegModule.setParams, (0, 0, 1000e18, 1e18)));
        vm.startPrank(alice);
        peg.swapIn(1000e6, alice);
        vm.expectRevert("PegModule/ceiling");
        peg.swapIn(1, alice);
        vm.stopPrank();
    }

    function testCannotSwapOutMoreThanReserve() public {
        _open(bob, weth, 10e18, 10_000e18);
        vm.prank(alice);
        peg.swapIn(1000e6, alice);
        vm.prank(bob);
        vm.expectRevert("PegModule/insufficient-reserve");
        peg.swapOut(1000e6 + 1, bob);
    }

    function testFuzzRoundTripNeverProfits(uint256 amount) public {
        amount = bound(amount, 1, 1_000_000e6);
        vm.startPrank(alice);
        uint256 out = peg.swapIn(amount, alice);
        assertLe(out, amount * 1e12);
        assertEq(peg.outstanding(), usdc.balanceOf(address(peg)) * 1e12);
        vm.stopPrank();
    }

    function testPause() public {
        vm.prank(guardian);
        peg.pause();
        vm.prank(alice);
        vm.expectRevert();
        peg.swapIn(1e6, alice);
    }
}
