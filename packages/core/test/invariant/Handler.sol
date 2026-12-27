// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CommonBase} from "forge-std/Base.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {AuctionHouse} from "../../src/AuctionHouse.sol";
import {PegModule} from "../../src/PegModule.sol";
import {PositionLedger} from "../../src/PositionLedger.sol";
import {SurplusBuffer} from "../../src/SurplusBuffer.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockFeed} from "../mocks/MockFeed.sol";

/// Random users against one WETH market. Calls that the contracts refuse just revert, the invariant run ignores them.
contract Handler is CommonBase, StdUtils {
    PositionLedger internal immutable ledger;
    AuctionHouse internal immutable auctionHouse;
    SurplusBuffer internal immutable buffer;
    PegModule internal immutable peg;
    MockERC20 internal immutable weth;
    MockERC20 internal immutable usdc;
    MockFeed internal immutable wethFeed;
    MockFeed internal immutable usdcFeed;

    address[4] internal users = [address(0x1001), address(0x1002), address(0x1003), address(0x1004)];

    constructor(
        PositionLedger ledger_,
        AuctionHouse auctionHouse_,
        SurplusBuffer buffer_,
        PegModule peg_,
        MockERC20 weth_,
        MockERC20 usdc_,
        MockFeed wethFeed_,
        MockFeed usdcFeed_
    ) {
        (ledger, auctionHouse, buffer, peg) = (ledger_, auctionHouse_, buffer_, peg_);
        (weth, usdc, wethFeed, usdcFeed) = (weth_, usdc_, wethFeed_, usdcFeed_);
        weth_.approve(address(ledger_), type(uint256).max);
        usdc_.approve(address(peg_), type(uint256).max);
    }

    function open(uint256 user, uint256 collateral, uint256 ltvBps) external {
        collateral = bound(collateral, 0.5e18, 500e18);
        uint256 id = ledger.open(address(weth), users[user % 4]);
        weth.mint(address(this), collateral);
        ledger.deposit(id, collateral);
        uint256 debt = collateral * uint256(wethFeed.answer()) / 1e8 * bound(ltvBps, 1000, 7500) / 10_000;
        vm.prank(users[user % 4]);
        ledger.borrow(id, debt, users[user % 4]);
    }

    function borrow(uint256 id, uint256 amount) external {
        id = _position(id);
        address owner = ledger.ownerOf(id);
        vm.prank(owner);
        ledger.borrow(id, bound(amount, 1, 100_000e18), owner);
    }

    function repay(uint256 id, uint256 amount) external {
        id = _position(id);
        amount = bound(amount, 1, ledger.debtOf(id) + 1);
        address payer = users[amount % 4];
        _fund(payer, amount);
        vm.prank(payer);
        ledger.repay(id, amount);
    }

    function withdraw(uint256 id, uint256 amount) external {
        id = _position(id);
        address owner = ledger.ownerOf(id);
        amount = bound(amount, 1, ledger.getPosition(id).collateralAmount);
        vm.prank(owner);
        ledger.withdraw(id, amount, owner);
    }

    function liquidate(uint256 id) external {
        ledger.liquidate(_position(id));
    }

    function take(uint256 id, uint256 maxLot) external {
        id = bound(id, 1, auctionHouse.auctionCount());
        uint256 lot = auctionHouse.getAuction(id).lot;
        maxLot = maxLot % 2 == 0 ? lot : bound(maxLot, 1, lot);
        address taker = users[maxLot % 4];
        _fund(taker, maxLot * auctionHouse.currentPrice(id) / 1e18 + 1);
        vm.prank(taker);
        auctionHouse.take(id, maxLot, type(uint256).max, taker, "");
    }

    function restart(uint256 id) external {
        auctionHouse.restart(bound(id, 1, auctionHouse.auctionCount()));
    }

    function settle() external {
        buffer.settle();
    }

    function movePrice(uint256 bps) external {
        int256 price = wethFeed.answer() * int256(bound(bps, 7000, 13_000)) / 10_000;
        if (price > 100e8 && price < 50_000e8) wethFeed.set(price);
    }

    function wait_(uint256 secs) external {
        vm.warp(vm.getBlockTimestamp() + bound(secs, 1, 3 days));
        wethFeed.set(wethFeed.answer());
        usdcFeed.set(usdcFeed.answer());
    }

    function _position(uint256 id) private view returns (uint256) {
        return bound(id, 1, ledger.positionCount());
    }

    function _fund(address user, uint256 amount) private {
        uint256 assetIn = amount / 0.99e12 + 1;
        usdc.mint(address(this), assetIn);
        peg.swapIn(assetIn, user);
    }
}
