// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IAccessManaged} from "@openzeppelin/contracts/access/manager/IAccessManaged.sol";
import {IAuctionHouse} from "../../src/interfaces/IAuctionHouse.sol";
import {IPositionLedger} from "../../src/interfaces/IPositionLedger.sol";
import {MarketRegistry} from "../../src/MarketRegistry.sol";
import {OracleHub} from "../../src/OracleHub.sol";
import {PositionLedger} from "../../src/PositionLedger.sol";
import {BaseTest} from "../utils/BaseTest.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract PositionLedgerTest is BaseTest {
    function test_OpenDepositBorrow() public {
        uint256 id = _open(alice, weth, 10e18, 10_000e18);

        IPositionLedger.Position memory pos = ledger.getPosition(id);
        assertEq(pos.collateral, address(weth));
        assertEq(pos.collateralAmount, 10e18);
        assertEq(ledger.ownerOf(id), alice);
        assertEq(ledger.debtOf(id), 10_000e18);
        assertEq(ostd.balanceOf(alice), 10_000e18);
        assertEq(weth.balanceOf(address(ledger)), 10e18);
        _assertSupplyBacked();
    }

    function test_OpenRevertsForUnlistedCollateral() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        vm.expectRevert(abi.encodeWithSelector(MarketRegistry.MarketNotListed.selector, address(other)));
        ledger.open(address(other), alice);
    }

    function test_BorrowUpToLimit() public {
        uint256 id = _open(alice, weth, 10e18, 0);
        vm.startPrank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(PositionLedger.ExceedsBorrowLtv.selector, 15_000e18 + 1, 15_000e18)
        );
        ledger.borrow(id, 15_000e18 + 1, alice);
        ledger.borrow(id, 15_000e18, alice);
        vm.stopPrank();
        assertFalse(ledger.isLiquidatable(id));
    }

    function test_BorrowBelowMinDebtReverts() public {
        uint256 id = _open(alice, weth, 10e18, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PositionLedger.BelowMinDebt.selector, 499e18, 500e18));
        ledger.borrow(id, 499e18, alice);
    }

    function test_OnlyAuthorizedCanBorrowAndWithdraw() public {
        uint256 id = _open(alice, weth, 10e18, 0);
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, bob, id));
        ledger.borrow(id, 1000e18, bob);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, bob, id));
        ledger.withdraw(id, 1e18, bob);
        vm.stopPrank();

        vm.prank(alice);
        ledger.approve(bob, id);
        vm.prank(bob);
        ledger.borrow(id, 1000e18, bob);
        assertEq(ostd.balanceOf(bob), 1000e18);
    }

    function test_AnyoneCanDepositAndRepay() public {
        uint256 id = _open(alice, weth, 10e18, 5000e18);
        _fund(bob, 2000e18);
        weth.mint(bob, 1e18);

        vm.startPrank(bob);
        weth.approve(address(ledger), 1e18);
        ledger.deposit(id, 1e18);
        ledger.repay(id, 2000e18);
        vm.stopPrank();

        assertEq(ledger.getPosition(id).collateralAmount, 11e18);
        assertEq(ledger.debtOf(id), 3000e18);
    }

    function test_RepayCapsAtDebt() public {
        uint256 id = _open(alice, weth, 10e18, 5000e18);
        _skip(365 days);
        assertApproxEqRel(ledger.debtOf(id), 5100e18, 1e12);

        _fund(alice, 1000e18);
        uint256 debt = ledger.debtOf(id);
        vm.prank(alice);
        uint256 repaid = ledger.repay(id, type(uint256).max);
        assertEq(repaid, debt);
        assertEq(ledger.debtOf(id), 0);

        IPositionLedger.Market memory market = ledger.getMarket(address(weth));
        assertEq(market.totalDebt, 0);
        assertEq(market.totalShares, 0);
        _assertSupplyBacked();
    }

    function test_RepayCannotLeaveDust() public {
        uint256 id = _open(alice, weth, 10e18, 1000e18);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PositionLedger.BelowMinDebt.selector, 400e18, 500e18));
        ledger.repay(id, 600e18);
    }

    function test_WithdrawKeepsBorrowLtv() public {
        uint256 id = _open(alice, weth, 10e18, 7500e18);
        vm.startPrank(alice);
        vm.expectRevert();
        ledger.withdraw(id, 5e18 + 1, alice);
        ledger.withdraw(id, 5e18, alice);
        vm.stopPrank();
        assertEq(weth.balanceOf(alice), 5e18);
    }

    function test_WithdrawWithoutDebtNeedsNoPrice() public {
        uint256 id = _open(alice, weth, 10e18, 0);
        wethFeed.setBroken(true);
        wethFallback.setBroken(true);
        vm.prank(alice);
        ledger.withdraw(id, 10e18, alice);
        assertEq(weth.balanceOf(alice), 10e18);
    }

    function test_BorrowNeedsPrice() public {
        uint256 id = _open(alice, weth, 10e18, 0);
        wethFeed.setBroken(true);
        wethFallback.setBroken(true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleHub.PriceUnavailable.selector, address(weth)));
        ledger.borrow(id, 1000e18, alice);
    }

    function test_FeesGoToBuffer() public {
        _open(alice, weth, 100e18, 50_000e18);
        _open(bob, weth, 100e18, 30_000e18);
        _skip(30 days);
        ledger.accrue(address(weth));

        uint256 fees = ledger.getMarket(address(weth)).totalDebt - 80_000e18;
        assertEq(ostd.balanceOf(address(buffer)), fees);
        assertApproxEqRel(fees, 130.3e18, 0.01e18);
        assertApproxEqAbs(ledger.debtOf(1) + ledger.debtOf(2), 80_000e18 + fees, 2);
        _assertSupplyBacked();
    }

    function testFuzz_ViewDebtMatchesAccrual(uint256 amount, uint32 elapsed) public {
        amount = bound(amount, 500e18, 100_000e18);
        uint256 id = _open(alice, weth, 100e18, amount);
        _open(bob, weth, 1e18, 777e18);
        skip(elapsed);
        uint256 viewed = ledger.debtOf(id);
        ledger.accrue(address(weth));
        assertEq(ledger.debtOf(id), viewed);
    }

    function test_DebtCeilings() public {
        IPositionLedger.MarketConfig memory config = ledger.getMarketConfig(address(weth));
        config.debtCeiling = 10_000e18;
        _governorCall(
            address(ledger), abi.encodeCall(MarketRegistry.setMarketConfig, (address(weth), config))
        );

        uint256 id = _open(alice, weth, 100e18, 10_000e18);
        vm.prank(alice);
        vm.expectRevert(PositionLedger.DebtCeilingExceeded.selector);
        ledger.borrow(id, 1, alice);

        _governorCall(address(ledger), abi.encodeCall(MarketRegistry.setGlobalDebtCeiling, (10_999e18)));
        uint256 btcId = _open(bob, wbtc, 1e8, 0);
        vm.prank(bob);
        vm.expectRevert(PositionLedger.DebtCeilingExceeded.selector);
        ledger.borrow(btcId, 1000e18, bob);
    }

    function test_ConfigChangeChargesOldFeeFirst() public {
        uint256 id = _open(alice, weth, 100e18, 50_000e18);
        IPositionLedger.MarketConfig memory config = ledger.getMarketConfig(address(weth));
        config.feePerSecond = 0;
        // the change is executed two days after it is scheduled
        _governorCall(
            address(ledger), abi.encodeCall(MarketRegistry.setMarketConfig, (address(weth), config))
        );
        uint256 debt = ledger.debtOf(id);
        assertApproxEqRel(debt - 50_000e18, 5.425e18, 0.01e18);
        _skip(100 days);
        assertEq(ledger.debtOf(id), debt);
    }

    function test_InvalidConfigReverts() public {
        IPositionLedger.MarketConfig memory config = ledger.getMarketConfig(address(weth));
        config.penaltyBps = 2500; // 80% * 1.25 leaves nothing
        bytes memory data = abi.encodeCall(MarketRegistry.setMarketConfig, (address(weth), config));
        vm.prank(governor);
        p.manager.schedule(address(ledger), data, 0);
        skip(2 days);
        vm.prank(governor);
        vm.expectRevert(MarketRegistry.InvalidMarketConfig.selector);
        ledger.setMarketConfig(address(weth), config);
    }

    function test_BorrowPause() public {
        uint256 id = _open(alice, weth, 10e18, 1000e18);
        vm.prank(guardian);
        ledger.setBorrowPaused(address(weth), true);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(PositionLedger.BorrowingPaused.selector, address(weth)));
        ledger.borrow(id, 1000e18, alice);
        // everything that lowers risk still works
        ledger.repay(id, 500e18);
        ledger.withdraw(id, 1e18, alice);
        vm.stopPrank();
    }

    function test_PositionTransferMovesControl() public {
        uint256 id = _open(alice, weth, 10e18, 1000e18);
        vm.prank(alice);
        ledger.transferFrom(alice, bob, id);
        vm.prank(alice);
        vm.expectRevert();
        ledger.withdraw(id, 1e18, alice);
        vm.prank(bob);
        ledger.withdraw(id, 1e18, bob);
    }

    function test_Restricted() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, address(this))
        );
        ledger.returnCollateral(1, 1);
        vm.prank(admin);
        vm.expectRevert(); // the admin has a delay too
        ledger.setAuctionHouse(IAuctionHouse(address(1)));
    }
}
