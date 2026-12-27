// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {AuctionHouse} from "../../src/AuctionHouse.sol";
import {PositionLedger} from "../../src/PositionLedger.sol";
import {MarketRegistry} from "../../src/MarketRegistry.sol";
import {IAuctionCallback} from "../../src/interfaces/IAuctionCallback.sol";
import {IAuctionHouse} from "../../src/interfaces/IAuctionHouse.sol";
import {IPositionLedger} from "../../src/interfaces/IPositionLedger.sol";
import {BaseTest} from "../utils/BaseTest.sol";

contract FlashTaker is IAuctionCallback {
    AuctionHouse internal immutable house;
    IERC20 internal immutable ostd;
    address internal immutable dealer;
    bool internal immutable reenter;

    constructor(AuctionHouse house_, IERC20 ostd_, address dealer_, bool reenter_) {
        (house, ostd, dealer, reenter) = (house_, ostd_, dealer_, reenter_);
    }

    function run(uint256 auctionId, uint256 maxLot) external returns (uint256, uint256) {
        return house.take(auctionId, maxLot, type(uint256).max, address(this), "x");
    }

    function onAuctionTake(uint256 auctionId, address collateral, uint256 slice, uint256 cost, bytes calldata)
        external
    {
        if (reenter) house.take(auctionId, 1, type(uint256).max, address(this), "");
        // "sell" the collateral to a dealer that pays exactly the cost
        IERC20(collateral).transfer(dealer, slice);
        ostd.transferFrom(dealer, address(this), cost);
    }
}

contract AuctionHouseTest is BaseTest {
    uint256 internal id;

    function setUp() public override {
        super.setUp();
        // 10 WETH at $2000 with 14,000 of debt; liquidation starts below $1750
        id = _open(alice, weth, 10e18, 14_000e18);
        _fund(bob, 100_000e18);
    }

    function _liquidateAt(int256 price) internal returns (uint256 auctionId) {
        wethFeed.set(price);
        vm.prank(keeper);
        auctionId = ledger.liquidate(id);
    }

    function test_HealthyPositionCannotBeLiquidated() public {
        wethFeed.set(1750e8);
        vm.expectRevert(abi.encodeWithSelector(PositionLedger.PositionHealthy.selector, id));
        ledger.liquidate(id);
    }

    function test_LiquidationMovesPositionIntoAuction() public {
        uint256 auctionId = _liquidateAt(1700e8);
        IAuctionHouse.Auction memory a = auctionHouse.getAuction(auctionId);
        assertEq(a.lot, 10e18);
        assertEq(a.principal, 14_000e18);
        assertEq(a.penalty, 1400e18);
        assertEq(a.startPrice, 1870e18);
        assertEq(a.endPrice, 850e18);
        assertEq(a.keeper, keeper);
        assertEq(ledger.debtOf(id), 0);
        assertEq(ledger.getPosition(id).collateralAmount, 0);
        assertEq(weth.balanceOf(address(auctionHouse)), 10e18);
        _assertSupplyBacked();
    }

    function test_PriceFallsLinearly() public {
        uint256 auctionId = _liquidateAt(1700e8);
        assertEq(auctionHouse.currentPrice(auctionId), 1870e18);
        skip(1 hours);
        assertEq(auctionHouse.currentPrice(auctionId), 1360e18);
        skip(1 hours);
        assertEq(auctionHouse.currentPrice(auctionId), 850e18);
        assertFalse(auctionHouse.isStale(auctionId));
        skip(1);
        assertTrue(auctionHouse.isStale(auctionId));
    }

    function test_FullTakeReturnsLeftoverAndPaysPenalty() public {
        uint256 auctionId = _liquidateAt(1700e8);
        uint256 before = ostd.balanceOf(address(buffer));
        vm.prank(bob);
        (uint256 slice, uint256 cost) = auctionHouse.take(auctionId, type(uint256).max, 1870e18, bob, "");

        assertEq(cost, 15_400e18);
        assertEq(slice, uint256(15_400e18) * 1e18 / 1870e18);
        assertEq(weth.balanceOf(bob), slice);
        assertEq(ledger.getPosition(id).collateralAmount, 10e18 - slice);
        assertEq(ostd.balanceOf(keeper), 140e18);
        assertEq(ostd.balanceOf(address(buffer)) - before, 1260e18);
        assertEq(auctionHouse.totalPrincipalInAuction(), 0);
        assertEq(buffer.badDebt(), 0);
        _assertSupplyBacked();

        // the owner can take the rest out
        vm.prank(alice);
        ledger.withdraw(id, 10e18 - slice, alice);
    }

    function test_PartialTakes() public {
        uint256 auctionId = _liquidateAt(1700e8);
        vm.startPrank(bob);
        (, uint256 cost) = auctionHouse.take(auctionId, 4e18, 1870e18, bob, "");
        assertEq(cost, 7480e18);
        assertEq(auctionHouse.getAuction(auctionId).principal, 6520e18);
        _assertSupplyBacked();
        auctionHouse.take(auctionId, 10e18, 1870e18, bob, "");
        vm.stopPrank();
        assertEq(auctionHouse.getAuction(auctionId).startedAt, 0);
        _assertSupplyBacked();
    }

    function test_CannotLeaveDust() public {
        uint256 auctionId = _liquidateAt(1700e8);
        vm.startPrank(bob);
        // leaves 40 OSTD owed
        vm.expectRevert(AuctionHouse.RemainderTooSmall.selector);
        auctionHouse.take(auctionId, uint256(15_360e18) * 1e18 / 1870e18, 1870e18, bob, "");
        // leaves 1 wei of collateral against a large debt
        skip(2 hours);
        vm.expectRevert(AuctionHouse.RemainderTooSmall.selector);
        auctionHouse.take(auctionId, 10e18 - 1, 1870e18, bob, "");
        vm.stopPrank();
    }

    function test_ShortfallBecomesBadDebt() public {
        uint256 auctionId = _liquidateAt(1000e8);
        skip(1 hours); // asks $800
        vm.prank(bob);
        (uint256 slice, uint256 cost) = auctionHouse.take(auctionId, type(uint256).max, 1000e18, bob, "");
        assertEq(slice, 10e18);
        assertEq(cost, 8000e18);
        assertEq(buffer.badDebt(), 6000e18);
        assertEq(ostd.balanceOf(keeper), 0);
        assertEq(auctionHouse.principalInAuction(address(weth)), 0);
        _assertSupplyBacked();
    }

    function test_MaxPrice() public {
        uint256 auctionId = _liquidateAt(1700e8);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(AuctionHouse.PriceAboveMax.selector, 1870e18, 1700e18));
        auctionHouse.take(auctionId, 1e18, 1700e18, bob, "");
    }

    function test_RestartWhenStale() public {
        uint256 auctionId = _liquidateAt(1700e8);
        vm.expectRevert(abi.encodeWithSelector(AuctionHouse.AuctionNotStale.selector, auctionId));
        auctionHouse.restart(auctionId);

        _skip(2 hours + 1);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(AuctionHouse.AuctionStale.selector, auctionId));
        auctionHouse.take(auctionId, 10e18, 2000e18, bob, "");

        wethFeed.set(1500e8);
        auctionHouse.restart(auctionId);
        assertEq(auctionHouse.currentPrice(auctionId), 1650e18);
        // the price moves, the amounts do not
        assertEq(auctionHouse.getAuction(auctionId).principal, 14_000e18);
    }

    function test_AuctionsOpenDuringPauseMustRestart() public {
        uint256 auctionId = _liquidateAt(1700e8);
        vm.prank(guardian);
        auctionHouse.pause();
        vm.prank(bob);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        auctionHouse.take(auctionId, 10e18, 2000e18, bob, "");

        _governorCall(address(auctionHouse), abi.encodeCall(AuctionHouse.unpause, ()));
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(AuctionHouse.AuctionStale.selector, auctionId));
        auctionHouse.take(auctionId, 10e18, 2000e18, bob, "");
        auctionHouse.restart(auctionId);
        vm.prank(bob);
        auctionHouse.take(auctionId, 10e18, 2000e18, bob, "");
    }

    function test_FlashTake() public {
        uint256 auctionId = _liquidateAt(1700e8);
        FlashTaker taker = new FlashTaker(auctionHouse, IERC20(address(ostd)), bob, false);
        vm.prank(bob);
        ostd.approve(address(taker), type(uint256).max);
        (uint256 slice,) = taker.run(auctionId, 10e18);
        assertEq(weth.balanceOf(bob), slice);
        assertEq(ostd.balanceOf(address(taker)), 0);
        _assertSupplyBacked();
    }

    function test_TakeIsNotReentrant() public {
        uint256 auctionId = _liquidateAt(1700e8);
        FlashTaker taker = new FlashTaker(auctionHouse, IERC20(address(ostd)), bob, true);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        taker.run(auctionId, 4e18);
    }

    function test_CapacityLimitsLiquidation() public {
        IPositionLedger.MarketConfig memory config = ledger.getMarketConfig(address(weth));
        config.maxAuctionDebt = 5000e18;
        _governorCall(
            address(ledger), abi.encodeCall(MarketRegistry.setMarketConfig, (address(weth), config))
        );
        uint256 debt = ledger.debtOf(id);

        uint256 auctionId = _liquidateAt(1500e8);
        assertEq(auctionHouse.getAuction(auctionId).principal, 5000e18);
        assertEq(auctionHouse.getAuction(auctionId).lot, uint256(10e18) * 5000e18 / debt);
        assertApproxEqAbs(ledger.debtOf(id), debt - 5000e18, 2);
        _assertSupplyBacked();

        vm.expectRevert(abi.encodeWithSelector(PositionLedger.AuctionCapacityReached.selector, address(weth)));
        ledger.liquidate(id);

        vm.prank(bob);
        auctionHouse.take(auctionId, type(uint256).max, 2000e18, bob, "");
        ledger.liquidate(id);
    }

    function test_EmptyLotIsBadDebtRightAway() public {
        vm.prank(address(ledger));
        assertEq(auctionHouse.start(address(weth), id, 0, 100e18, 10e18, keeper), 0);
        assertEq(buffer.badDebt(), 100e18);
        assertEq(auctionHouse.totalPrincipalInAuction(), 0);
    }

    function testFuzz_TakeNeverSellsBelowAskingPrice(uint256 maxLot, uint256 elapsed, uint256 price) public {
        price = bound(price, 100e8, 1749e8);
        elapsed = bound(elapsed, 0, 2 hours);
        maxLot = bound(maxLot, 1, 11e18);
        uint256 auctionId = _liquidateAt(int256(price));
        skip(elapsed);
        uint256 ask = auctionHouse.currentPrice(auctionId);
        vm.prank(bob);
        try auctionHouse.take(auctionId, maxLot, type(uint256).max, bob, "") returns (
            uint256 slice, uint256 cost
        ) {
            assertGe(cost * 1e18, slice * ask);
            assertLe(slice, maxLot);
        } catch (bytes memory err) {
            assertEq(bytes4(err), AuctionHouse.RemainderTooSmall.selector);
        }
        _assertSupplyBacked();
    }
}
