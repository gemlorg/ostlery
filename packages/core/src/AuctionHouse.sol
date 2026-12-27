// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IAuctionCallback} from "./interfaces/IAuctionCallback.sol";
import {IAuctionHouse} from "./interfaces/IAuctionHouse.sol";
import {IOracleHub} from "./interfaces/IOracleHub.sol";
import {IOstleryDollar} from "./interfaces/IOstleryDollar.sol";
import {IPositionLedger} from "./interfaces/IPositionLedger.sol";
import {ISurplusBuffer} from "./interfaces/ISurplusBuffer.sol";

/// @title AuctionHouse
/// @notice Sells the collateral of liquidated positions in descending price auctions.
///
/// The asking price falls linearly from `startBps` to `endBps` of the oracle price over `duration`. Buyers take
/// all or part of the lot at the current price. The sale stops once debt and penalty are covered and the rest
/// of the lot goes back to the position. If the lot runs out first, the missing principal becomes bad debt.
/// The stability fee does not accrue on debt under auction.
contract AuctionHouse is IAuctionHouse, AccessManaged, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;

    struct AuctionConfig {
        uint16 startBps;
        uint16 endBps;
        uint16 keeperShareBps; // part of the collected penalty paid to whoever triggered the liquidation
        uint32 duration;
    }

    struct Fill {
        uint256 slice;
        uint256 cost;
        uint256 principalPaid;
        uint256 penaltyPaid;
        uint256 shortfall; // principal that is lost because the lot ran out
        uint256 lotLeft;
        bool closed;
    }

    uint256 private constant BPS = 10_000;

    IOstleryDollar public immutable ostd;
    IOracleHub public immutable oracle;
    IPositionLedger public immutable ledger;
    ISurplusBuffer public immutable buffer;

    uint256 public auctionCount;
    uint256 public totalPrincipalInAuction;
    mapping(address collateral => uint256) public principalInAuction;
    mapping(address collateral => AuctionConfig) public auctionConfig;
    /// @dev Prices keep falling on the clock while takes are paused, so auctions from before an unpause must be
    ///      restarted before anyone can buy from them.
    uint256 public lastUnpausedAt;

    mapping(uint256 auctionId => Auction) private _auctions;

    event AuctionConfigSet(address indexed collateral, AuctionConfig config);
    event AuctionStarted(
        uint256 indexed auctionId,
        address indexed collateral,
        uint256 indexed positionId,
        uint256 lot,
        uint256 owed,
        uint256 startPrice
    );
    event AuctionRestarted(uint256 indexed auctionId, uint256 startPrice);
    event Taken(uint256 indexed auctionId, address indexed taker, uint256 slice, uint256 cost, uint256 price);
    event AuctionClosed(uint256 indexed auctionId, uint256 collateralReturned, uint256 badDebt);

    error InvalidAuctionConfig();
    error AuctionNotConfigured(address collateral);
    error AuctionNotFound(uint256 auctionId);
    error AuctionStale(uint256 auctionId);
    error AuctionNotStale(uint256 auctionId);
    error PriceAboveMax(uint256 price, uint256 maxPrice);
    error NothingToTake();
    error RemainderTooSmall();

    constructor(
        address authority_,
        IOstleryDollar ostd_,
        IOracleHub oracle_,
        IPositionLedger ledger_,
        ISurplusBuffer buffer_
    ) AccessManaged(authority_) {
        ostd = ostd_;
        oracle = oracle_;
        ledger = ledger_;
        buffer = buffer_;
    }

    // ------------------------------------------------------------------------------------------------
    // Governance
    // ------------------------------------------------------------------------------------------------

    /// @notice Applies to auctions started or restarted from now on, except the keeper share, which applies to every
    ///         later take.
    function setAuctionConfig(address collateral, AuctionConfig calldata config) external restricted {
        if (
            config.startBps < BPS || config.endBps == 0 || config.endBps >= config.startBps
                || config.keeperShareBps > BPS || config.duration < 10 minutes || config.duration > 2 days
        ) revert InvalidAuctionConfig();
        auctionConfig[collateral] = config;
        emit AuctionConfigSet(collateral, config);
    }

    /// @notice Stops new liquidations, takes and restarts.
    function pause() external restricted {
        _pause();
    }

    function unpause() external restricted {
        lastUnpausedAt = block.timestamp;
        _unpause();
    }

    // ------------------------------------------------------------------------------------------------
    // Auctions
    // ------------------------------------------------------------------------------------------------

    /// @notice Called by the ledger, which transfers `lot` first.
    function start(
        address collateral,
        uint256 positionId,
        uint256 lot,
        uint256 principal,
        uint256 penalty,
        address keeper
    ) external restricted nonReentrant whenNotPaused returns (uint256 auctionId) {
        // With nothing to sell nobody could ever take, and the auction would hold its principal forever.
        if (lot == 0) {
            buffer.recordBadDebt(principal);
            return 0;
        }

        auctionId = ++auctionCount;
        Auction storage auction = _auctions[auctionId];
        auction.collateral = collateral;
        auction.keeper = keeper;
        auction.unit = ledger.getMarket(collateral).unit;
        auction.positionId = positionId;
        auction.lot = lot.toUint128();
        auction.principal = principal.toUint128();
        auction.penalty = penalty.toUint128();
        principalInAuction[collateral] += principal;
        totalPrincipalInAuction += principal;
        _resetPrice(auction);
        emit AuctionStarted(auctionId, collateral, positionId, lot, principal + penalty, auction.startPrice);
    }

    /// @notice Restarts an auction that has run its full duration, or that was open during a pause, from the current
    ///         oracle price. Anyone can call it.
    function restart(uint256 auctionId) external nonReentrant whenNotPaused {
        if (!isStale(auctionId)) revert AuctionNotStale(auctionId);
        Auction storage auction = _auctions[auctionId];
        _resetPrice(auction);
        emit AuctionRestarted(auctionId, auction.startPrice);
    }

    /// @notice Buys up to `maxLot` of the collateral at the current price, sending it to `to`.
    /// @param maxPrice Highest acceptable price, 18 decimals per whole token.
    /// @param data When not empty, the caller is called back between receiving the collateral and paying.
    /// @return slice Collateral bought. Less than `maxLot` when a smaller amount covers what is owed.
    /// @return cost OSTD burned from the caller.
    function take(uint256 auctionId, uint256 maxLot, uint256 maxPrice, address to, bytes calldata data)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 slice, uint256 cost)
    {
        if (isStale(auctionId)) revert AuctionStale(auctionId);
        Auction memory auction = _auctions[auctionId];
        uint256 price = _priceOf(auction);
        if (price > maxPrice) revert PriceAboveMax(price, maxPrice);

        Fill memory fill = _quote(auction, price, maxLot);
        (slice, cost) = (fill.slice, fill.cost);
        _applyFill(auctionId, auction, fill);

        IERC20(auction.collateral).safeTransfer(to, slice);
        if (data.length != 0) {
            IAuctionCallback(msg.sender).onAuctionTake(auctionId, auction.collateral, slice, cost, data);
        }
        ostd.burn(msg.sender, cost);
        emit Taken(auctionId, msg.sender, slice, cost, price);

        _payPenalty(auction.collateral, auction.keeper, fill.penaltyPaid);
        if (fill.closed) _close(auctionId, auction, fill.lotLeft, fill.shortfall);
    }

    /// @dev Rounds the cost up and the slice down.
    function _quote(Auction memory auction, uint256 price, uint256 maxLot)
        private
        view
        returns (Fill memory fill)
    {
        uint256 owed = uint256(auction.principal) + auction.penalty;
        fill.slice = Math.min(maxLot, auction.lot);
        fill.cost = Math.mulDiv(fill.slice, price, auction.unit, Math.Rounding.Ceil);
        if (fill.cost >= owed) {
            fill.cost = owed;
            fill.slice = Math.min(fill.slice, Math.mulDiv(owed, auction.unit, price));
        }
        if (fill.slice == 0) revert NothingToTake();

        fill.lotLeft = auction.lot - fill.slice;
        uint256 owedLeft = owed - fill.cost;
        fill.closed = fill.lotLeft == 0 || owedLeft == 0;
        // What stays behind has to be worth someone's gas, on both sides.
        if (!fill.closed) {
            uint256 minLeft = ledger.minDebtOf(auction.collateral);
            if (owedLeft < minLeft || Math.mulDiv(fill.lotLeft, price, auction.unit) < minLeft) {
                revert RemainderTooSmall();
            }
        }

        fill.principalPaid = Math.min(fill.cost, auction.principal);
        fill.penaltyPaid = fill.cost - fill.principalPaid;
        if (fill.closed) fill.shortfall = auction.principal - fill.principalPaid;
    }

    function _applyFill(uint256 auctionId, Auction memory auction, Fill memory fill) private {
        principalInAuction[auction.collateral] -= fill.principalPaid + fill.shortfall;
        totalPrincipalInAuction -= fill.principalPaid + fill.shortfall;
        if (fill.closed) {
            delete _auctions[auctionId];
        } else {
            Auction storage stored = _auctions[auctionId];
            stored.lot = uint128(fill.lotLeft);
            stored.principal = uint128(auction.principal - fill.principalPaid);
            stored.penalty = uint128(auction.penalty - fill.penaltyPaid);
        }
    }

    /// @dev The take burned the penalty together with the principal. This mints it back to its recipients.
    function _payPenalty(address collateral, address keeper, uint256 amount) private {
        if (amount == 0) return;
        uint256 tip = amount * auctionConfig[collateral].keeperShareBps / BPS;
        if (tip != 0) ostd.mint(keeper, tip);
        ostd.mint(address(buffer), amount - tip);
    }

    function _close(uint256 auctionId, Auction memory auction, uint256 lotLeft, uint256 shortfall) private {
        if (lotLeft != 0) {
            IERC20(auction.collateral).safeTransfer(address(ledger), lotLeft);
            ledger.returnCollateral(auction.positionId, lotLeft);
        }
        if (shortfall != 0) buffer.recordBadDebt(shortfall);
        emit AuctionClosed(auctionId, lotLeft, shortfall);
    }

    function _resetPrice(Auction storage auction) private {
        AuctionConfig memory config = auctionConfig[auction.collateral];
        if (config.duration == 0) revert AuctionNotConfigured(auction.collateral);
        uint256 price = oracle.price(auction.collateral);
        auction.startPrice = (price * config.startBps / BPS).toUint128();
        auction.endPrice = (price * config.endBps / BPS).toUint128();
        auction.duration = config.duration;
        auction.startedAt = uint64(block.timestamp);
    }

    function _priceOf(Auction memory auction) private view returns (uint256) {
        uint256 elapsed = block.timestamp - auction.startedAt;
        if (elapsed >= auction.duration) return auction.endPrice;
        uint256 drop = uint256(auction.startPrice - auction.endPrice) * elapsed / auction.duration;
        return auction.startPrice - drop;
    }

    // ------------------------------------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------------------------------------

    /// @return Whether the auction has to be restarted before anyone can buy from it.
    function isStale(uint256 auctionId) public view returns (bool) {
        Auction storage auction = _auctions[auctionId];
        if (auction.startedAt == 0) revert AuctionNotFound(auctionId);
        return
            block.timestamp > uint256(auction.startedAt) + auction.duration
                || auction.startedAt < lastUnpausedAt;
    }

    function currentPrice(uint256 auctionId) external view returns (uint256) {
        if (_auctions[auctionId].startedAt == 0) revert AuctionNotFound(auctionId);
        return _priceOf(_auctions[auctionId]);
    }

    /// @notice All zeros once the auction is closed.
    function getAuction(uint256 auctionId) external view returns (Auction memory) {
        return _auctions[auctionId];
    }
}
