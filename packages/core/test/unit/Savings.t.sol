// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {SavingsVault} from "../../src/SavingsVault.sol";
import {SurplusBuffer} from "../../src/SurplusBuffer.sol";
import {BaseTest} from "../utils/BaseTest.sol";

/// Surplus buffer and savings vault together, they are not much use apart.
contract SavingsTest is BaseTest {
    function _save(address user, uint256 amount) internal returns (uint256 shares) {
        _fund(user, amount);
        vm.startPrank(user);
        ostd.approve(address(savings), amount);
        shares = savings.deposit(amount, user);
        vm.stopPrank();
    }

    function test_DistributeStreamsToSavers() public {
        _save(alice, 10_000e18);
        _fund(address(buffer), 11_000e18);
        uint256 excess = ostd.balanceOf(address(buffer)) - 10_000e18;

        (uint256 toSavings, uint256 toTreasury) = buffer.distribute();
        assertEq(toSavings, excess * 8000 / 10_000);
        assertEq(toTreasury, excess - toSavings);
        assertEq(ostd.balanceOf(treasury), toTreasury);
        assertEq(ostd.balanceOf(address(buffer)), 10_000e18);

        // nothing is released at first
        assertEq(savings.totalAssets(), 10_000e18);
        skip(3.5 days);
        assertApproxEqAbs(savings.totalAssets(), 10_000e18 + toSavings / 2, 1);
        skip(3.5 days);
        assertEq(savings.totalAssets(), 10_000e18 + toSavings);

        vm.startPrank(alice);
        uint256 out = savings.redeem(savings.balanceOf(alice), alice, alice);
        vm.stopPrank();
        assertApproxEqAbs(out, 10_000e18 + toSavings, 1e6);
    }

    function test_StreamIsReturnedWhenEverybodyLeaves() public {
        _save(alice, 10_000e18);
        _fund(address(buffer), 11_000e18);
        (uint256 toSavings,) = buffer.distribute();
        _skip(1 days);
        vm.startPrank(alice);
        savings.redeem(savings.balanceOf(alice), alice, alice);
        vm.stopPrank();
        assertEq(ostd.balanceOf(address(savings)), 0);
        assertApproxEqRel(ostd.balanceOf(address(buffer)), 10_000e18 + toSavings * 6 / 7, 1e6);

        // the next saver starts from a clean vault, and the rewards can go out again
        assertEq(_save(bob, 100e18), 100e24);
        buffer.distribute();
    }

    function test_StreamsDoNotOverlap() public {
        _save(alice, 10_000e18);
        _fund(address(buffer), 11_000e18);
        buffer.distribute();
        _fund(address(buffer), 1000e18);
        vm.expectRevert(SurplusBuffer.StreamActive.selector);
        buffer.distribute();
        _skip(7 days);
        buffer.distribute();
    }

    function test_DistributeNeedsSavers() public {
        _fund(address(buffer), 11_000e18);
        vm.expectRevert(SurplusBuffer.NoSavers.selector);
        buffer.distribute();
        _save(alice, 0.9e18);
        vm.expectRevert(SurplusBuffer.NoSavers.selector);
        buffer.distribute();
        _save(alice, 0.1e18);
        buffer.distribute();
    }

    function test_DistributeKeepsTarget() public {
        _save(alice, 1e18);
        _fund(address(buffer), 10_050e18);
        vm.expectRevert(SurplusBuffer.BelowMinDistribution.selector);
        buffer.distribute();
    }

    function test_BadDebtComesFirst() public {
        _save(alice, 1000e18);
        // Stands in for a loss from an auction. The supply identity does not hold in this test because the same
        // debt was never minted.
        vm.prank(address(auctionHouse));
        buffer.recordBadDebt(5000e18);

        _fund(address(buffer), 2000e18);
        uint256 balance = ostd.balanceOf(address(buffer));
        assertEq(buffer.settle(), balance);
        assertEq(buffer.badDebt(), 5000e18 - balance);
        vm.expectRevert(abi.encodeWithSelector(SurplusBuffer.BadDebtOutstanding.selector, 5000e18 - balance));
        buffer.distribute();

        _fund(address(buffer), 20_000e18);
        buffer.distribute();
        assertEq(buffer.badDebt(), 0);
    }

    function test_NotifyRewardIsRestricted() public {
        vm.expectRevert();
        savings.notifyReward(1);
    }

    function test_InflationAttackDoesNotPay() public {
        _save(bob, 1);
        _fund(bob, 1000e18);
        vm.prank(bob);
        ostd.transfer(address(savings), 1000e18);
        uint256 shares = _save(alice, 500e18);
        assertGt(shares, 0);

        vm.startPrank(bob);
        uint256 back = savings.redeem(savings.balanceOf(bob), bob, bob);
        vm.stopPrank();
        assertLt(back, 1000e18);
        assertApproxEqRel(savings.previewRedeem(shares), 500e18, 0.01e18);
    }
}
