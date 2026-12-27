// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MarketRegistry} from "../../src/MarketRegistry.sol";
import {BaseTest} from "../utils/BaseTest.sol";

contract LifecycleTest is BaseTest {
    /// Two markets, a crash, one auction that covers its debt and one that does not, and fees paying for the loss.
    function test_CrashAndRecovery() public {
        uint256 safe = _open(alice, weth, 100e18, 20_000e18);
        uint256 covered = _open(alice, weth, 10e18, 14_500e18);
        uint256 underwater = _open(bob, wbtc, 1e8, 38_000e18);
        _skip(20 days);

        wethFeed.set(1800e8);
        wbtcFeed.set(38_000e8);
        assertFalse(ledger.isLiquidatable(safe));
        assertTrue(ledger.isLiquidatable(covered));
        assertTrue(ledger.isLiquidatable(underwater));
        uint256 first = ledger.liquidate(covered);
        uint256 second = ledger.liquidate(underwater);
        _assertSupplyBacked();

        _fund(keeper, 100_000e18);
        skip(30 minutes);
        vm.startPrank(keeper);
        auctionHouse.take(first, type(uint256).max, type(uint256).max, keeper, "");
        skip(75 minutes);
        auctionHouse.take(second, type(uint256).max, type(uint256).max, keeper, "");
        vm.stopPrank();

        assertGt(ledger.getPosition(covered).collateralAmount, 0);
        assertEq(ledger.getPosition(underwater).collateralAmount, 0);
        assertGt(buffer.badDebt(), 0);
        _assertSupplyBacked();

        // penalties and fees already in the buffer pay part of it, later income the rest
        buffer.settle();
        _assertSupplyBacked();
        _fund(address(buffer), buffer.badDebt());
        buffer.settle();
        assertEq(buffer.badDebt(), 0);
        _assertSupplyBacked();

        // the safe position was never touched
        _fund(alice, 1000e18);
        vm.startPrank(alice);
        ledger.repay(safe, type(uint256).max);
        ledger.withdraw(safe, 100e18, alice);
        vm.stopPrank();
        assertEq(ledger.globalDebt(), 0);
        assertEq(ledger.getMarket(address(weth)).totalShares, 0);
    }

    function test_GuardianCancelsGovernor() public {
        bytes memory data = abi.encodeCall(MarketRegistry.setGlobalDebtCeiling, (1));
        vm.prank(governor);
        p.manager.schedule(address(ledger), data, 0);
        vm.prank(guardian);
        p.manager.cancel(governor, address(ledger), data);
        skip(2 days);
        vm.prank(governor);
        vm.expectRevert();
        ledger.setGlobalDebtCeiling(1);
    }

    /// The deployer must not keep anything.
    function test_DeployerHasNoRoles() public view {
        (bool isAdmin,) = p.manager.hasRole(0, address(this));
        (bool isGovernor,) = p.manager.hasRole(1, address(this));
        assertFalse(isAdmin);
        assertFalse(isGovernor);
        assertFalse(ostd.hasRole(ostd.DEFAULT_ADMIN_ROLE(), address(this)));
        assertFalse(ostd.hasRole(ostd.MINTER_ROLE(), address(this)));
        (, uint32 adminDelay) = p.manager.hasRole(0, admin);
        assertEq(adminDelay, 5 days);
    }
}
