// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AuctionHouse} from "@ostlery/core/AuctionHouse.sol";
import {PositionLedger} from "@ostlery/core/PositionLedger.sol";
import {IAuctionHouse} from "@ostlery/core/interfaces/IAuctionHouse.sol";
import {IOracleHub} from "@ostlery/core/interfaces/IOracleHub.sol";
import {IPositionLedger} from "@ostlery/core/interfaces/IPositionLedger.sol";

/// @title PositionLens
/// @notice Batched reads for the keeper and the frontend. Not meant to be called from other contracts.
contract PositionLens {
    uint256 private constant BPS = 10_000;

    struct PositionView {
        uint256 id;
        address owner;
        address collateral;
        uint256 collateralAmount;
        uint256 debt;
        uint256 ltvBps; // max uint when there is debt but no price or no collateral value
        bool liquidatable; // false when there is no price
    }

    struct AuctionView {
        uint256 id;
        address collateral;
        uint256 lot;
        uint256 owed;
        uint256 price;
        uint256 unit;
        bool stale;
    }

    PositionLedger public immutable ledger;
    AuctionHouse public immutable auctionHouse;
    IOracleHub public immutable oracle;

    constructor(PositionLedger ledger_, AuctionHouse auctionHouse_) {
        ledger = ledger_;
        auctionHouse = auctionHouse_;
        oracle = ledger_.oracle();
    }

    /// @notice Positions `from` to `to`, both included. `to` is cut to the last existing position.
    function positions(uint256 from, uint256 to) external view returns (PositionView[] memory views) {
        uint256 last = ledger.positionCount();
        if (to > last) to = last;
        if (from == 0) from = 1;
        if (from > to) return views;
        views = new PositionView[](to - from + 1);
        for (uint256 i; i < views.length; ++i) {
            views[i] = position(from + i);
        }
    }

    function position(uint256 id) public view returns (PositionView memory v) {
        IPositionLedger.Position memory pos = ledger.getPosition(id);
        v.id = id;
        v.owner = ledger.ownerOf(id);
        v.collateral = pos.collateral;
        v.collateralAmount = pos.collateralAmount;
        v.debt = ledger.debtOf(id);
        if (v.debt == 0) return v;

        try oracle.price(pos.collateral) returns (uint256 price) {
            uint256 value = uint256(pos.collateralAmount) * price / ledger.getMarket(pos.collateral).unit;
            v.ltvBps = value == 0 ? type(uint256).max : v.debt * BPS / value;
            v.liquidatable = ledger.isLiquidatable(id);
        } catch {
            v.ltvBps = type(uint256).max;
        }
    }

    /// @notice Open auctions with ids `from` to `to`, both included. Closed ones are left out.
    function openAuctions(uint256 from, uint256 to) external view returns (AuctionView[] memory views) {
        uint256 last = auctionHouse.auctionCount();
        if (to > last) to = last;
        if (from == 0) from = 1;
        if (from > to) return views;

        views = new AuctionView[](to - from + 1);
        uint256 count;
        for (uint256 id = from; id <= to; ++id) {
            IAuctionHouse.Auction memory a = auctionHouse.getAuction(id);
            if (a.startedAt == 0) continue;
            views[count++] = AuctionView({
                id: id,
                collateral: a.collateral,
                lot: a.lot,
                owed: uint256(a.principal) + a.penalty,
                price: auctionHouse.currentPrice(id),
                unit: a.unit,
                stale: auctionHouse.isStale(id)
            });
        }
        assembly ("memory-safe") {
            mstore(views, count)
        }
    }
}
