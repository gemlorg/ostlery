// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {MarketRegistry} from "./MarketRegistry.sol";
import {IAuctionHouse} from "./interfaces/IAuctionHouse.sol";
import {IOracleHub} from "./interfaces/IOracleHub.sol";
import {IOstleryDollar} from "./interfaces/IOstleryDollar.sol";
import {DebtMath} from "./libraries/DebtMath.sol";

/// @title PositionLedger
/// @notice Collateralised debt positions. Each position is an ERC-721 token holding one kind of collateral;
///         an account can own any number of them. ERC-721 approval doubles as the right to manage a position.
contract PositionLedger is ERC721, MarketRegistry, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;

    IOracleHub public immutable oracle;
    IAuctionHouse public auctionHouse;

    uint256 public positionCount;
    mapping(uint256 positionId => Position) private _positions;

    event AuctionHouseSet(address auctionHouse);
    event Opened(uint256 indexed positionId, address indexed collateral, address indexed owner);
    event Deposited(uint256 indexed positionId, address indexed from, uint256 amount);
    event Withdrawn(uint256 indexed positionId, address indexed to, uint256 amount);
    event Borrowed(uint256 indexed positionId, address indexed to, uint256 amount, uint256 shares);
    event Repaid(uint256 indexed positionId, address indexed from, uint256 amount, uint256 shares);
    event Liquidated(
        uint256 indexed positionId,
        uint256 indexed auctionId,
        address indexed keeper,
        uint256 collateralSeized,
        uint256 debtSeized
    );
    event CollateralReturned(uint256 indexed positionId, uint256 amount);

    error AuctionHouseAlreadySet();
    error ZeroAmount();
    error ZeroAddress();
    error BorrowingPaused(address collateral);
    error DebtCeilingExceeded();
    error BelowMinDebt(uint256 debt, uint256 minDebt);
    error InsufficientCollateral();
    error ExceedsBorrowLtv(uint256 debt, uint256 maxDebt);
    error PositionHealthy(uint256 positionId);
    error AuctionCapacityReached(address collateral);

    constructor(address authority_, IOstleryDollar ostd_, IOracleHub oracle_, address surplusBuffer_)
        AccessManaged(authority_)
        MarketRegistry(ostd_, surplusBuffer_)
        ERC721("Ostlery Position", "OSTPOS")
    {
        oracle = oracle_;
    }

    /// @notice Completes the deployment. The auction house needs the ledger's address, so it comes second.
    function setAuctionHouse(IAuctionHouse auctionHouse_) external restricted {
        if (address(auctionHouse) != address(0)) revert AuctionHouseAlreadySet();
        if (address(auctionHouse_) == address(0)) revert ZeroAddress();
        auctionHouse = auctionHouse_;
        emit AuctionHouseSet(address(auctionHouse_));
    }

    // ------------------------------------------------------------------------------------------------
    // Position management
    // ------------------------------------------------------------------------------------------------

    function open(address collateral, address to) external returns (uint256 positionId) {
        _requireListed(collateral);
        positionId = ++positionCount;
        _positions[positionId].collateral = collateral;
        _mint(to, positionId);
        emit Opened(positionId, collateral, to);
    }

    /// @notice Anyone can add collateral to any position.
    function deposit(uint256 positionId, uint256 amount) external nonReentrant {
        _requireOwned(positionId);
        if (amount == 0) revert ZeroAmount();
        address collateral = _positions[positionId].collateral;
        _creditCollateral(positionId, collateral, amount);
        IERC20(collateral).safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(positionId, msg.sender, amount);
    }

    function withdraw(uint256 positionId, uint256 amount, address to) external nonReentrant {
        _checkAuthorized(ownerOf(positionId), msg.sender, positionId);
        if (amount == 0) revert ZeroAmount();
        Position storage position = _positions[positionId];
        address collateral = position.collateral;
        if (amount > position.collateralAmount) revert InsufficientCollateral();

        _accrue(collateral);
        position.collateralAmount -= uint128(amount);
        _markets[collateral].totalCollateral -= uint128(amount);
        _requireWithinBorrowLtv(positionId);

        IERC20(collateral).safeTransfer(to, amount);
        emit Withdrawn(positionId, to, amount);
    }

    function borrow(uint256 positionId, uint256 amount, address to) external nonReentrant {
        _checkAuthorized(ownerOf(positionId), msg.sender, positionId);
        if (amount == 0) revert ZeroAmount();
        Position storage position = _positions[positionId];
        address collateral = position.collateral;
        if (borrowPaused[collateral]) revert BorrowingPaused(collateral);

        _accrue(collateral);
        Market storage market = _markets[collateral];
        MarketConfig storage config = _configs[collateral];
        uint256 shares = DebtMath.toSharesUp(amount, market.totalDebt, market.totalShares);
        market.totalDebt += amount.toUint128();
        market.totalShares += shares.toUint128();
        position.debtShares += shares.toUint128();
        globalDebt += amount;
        if (market.totalDebt > config.debtCeiling || globalDebt > globalDebtCeiling) {
            revert DebtCeilingExceeded();
        }

        uint256 debt = _debtOf(position);
        if (debt < config.minDebt) revert BelowMinDebt(debt, config.minDebt);
        _requireWithinBorrowLtv(positionId);

        ostd.mint(to, amount);
        emit Borrowed(positionId, to, amount, shares);
    }

    /// @notice Repays up to `amount` from the caller's balance; anyone can repay any position. An amount above the
    ///         debt repays all of it. OSTD is burned directly, so no approval is needed.
    function repay(uint256 positionId, uint256 amount) external nonReentrant returns (uint256 repaid) {
        _requireOwned(positionId);
        if (amount == 0) revert ZeroAmount();
        Position storage position = _positions[positionId];
        address collateral = position.collateral;
        _accrue(collateral);

        uint256 debt = _debtOf(position);
        uint256 shares;
        if (amount >= debt) {
            repaid = debt;
            shares = position.debtShares;
        } else {
            Market storage market = _markets[collateral];
            repaid = amount;
            shares = DebtMath.toSharesDown(amount, market.totalDebt, market.totalShares);
        }
        _removeDebt(position, collateral, repaid, shares);
        uint256 remaining = _debtOf(position);
        uint256 minDebt = _configs[collateral].minDebt;
        if (remaining != 0 && remaining < minDebt) revert BelowMinDebt(remaining, minDebt);

        ostd.burn(msg.sender, repaid);
        emit Repaid(positionId, msg.sender, repaid, shares);
    }

    // ------------------------------------------------------------------------------------------------
    // Liquidation
    // ------------------------------------------------------------------------------------------------

    /// @notice Moves the debt and collateral of an unhealthy position into an auction. When the market has no room
    ///         for the whole debt under `maxAuctionDebt`, a proportional part of the position is moved instead.
    function liquidate(uint256 positionId) external nonReentrant returns (uint256 auctionId) {
        Position storage position = _positions[positionId];
        address collateral = position.collateral;
        _accrue(collateral);

        uint256 debt = _debtOf(position);
        uint256 value = _collateralValue(position);
        if (debt <= value * _configs[collateral].liquidationLtvBps / DebtMath.BPS) {
            revert PositionHealthy(positionId);
        }

        uint256 seizedDebt = _auctionableDebt(collateral, debt);
        uint256 seizedShares = position.debtShares;
        uint256 lot = position.collateralAmount;
        if (seizedDebt < debt) {
            seizedShares = DebtMath.toSharesDown(
                seizedDebt, _markets[collateral].totalDebt, _markets[collateral].totalShares
            );
            lot = Math.mulDiv(lot, seizedDebt, debt);
        }

        _removeDebt(position, collateral, seizedDebt, seizedShares);
        position.collateralAmount -= uint128(lot);
        _markets[collateral].totalCollateral -= uint128(lot);

        uint256 penalty = seizedDebt * _configs[collateral].penaltyBps / DebtMath.BPS;
        IERC20(collateral).safeTransfer(address(auctionHouse), lot);
        auctionId = auctionHouse.start(collateral, positionId, lot, seizedDebt, penalty, msg.sender);
        emit Liquidated(positionId, auctionId, msg.sender, lot, seizedDebt);
    }

    /// @notice Credits collateral left over from an auction. The auction house transfers it before calling.
    function returnCollateral(uint256 positionId, uint256 amount) external restricted nonReentrant {
        _creditCollateral(positionId, _positions[positionId].collateral, amount);
        emit CollateralReturned(positionId, amount);
    }

    /// @dev The cap is soft: it is overshot by less than `minDebt` rather than leaving a dusty position behind.
    function _auctionableDebt(address collateral, uint256 debt) private view returns (uint256) {
        MarketConfig storage config = _configs[collateral];
        uint256 inAuction = auctionHouse.principalInAuction(collateral);
        uint256 room = config.maxAuctionDebt > inAuction ? config.maxAuctionDebt - inAuction : 0;
        if (room < config.minDebt) revert AuctionCapacityReached(collateral);
        if (debt < room + config.minDebt) return debt;
        return room;
    }

    // ------------------------------------------------------------------------------------------------
    // Internal accounting
    // ------------------------------------------------------------------------------------------------

    function _creditCollateral(uint256 positionId, address collateral, uint256 amount) private {
        uint128 amount128 = amount.toUint128();
        _positions[positionId].collateralAmount += amount128;
        _markets[collateral].totalCollateral += amount128;
    }

    function _removeDebt(Position storage position, address collateral, uint256 debt, uint256 shares)
        private
    {
        Market storage market = _markets[collateral];
        market.totalDebt -= debt.toUint128();
        market.totalShares -= shares.toUint128();
        position.debtShares -= shares.toUint128();
        globalDebt -= debt;
    }

    /// @dev Only correct right after an accrual.
    function _debtOf(Position storage position) private view returns (uint256) {
        Market storage market = _markets[position.collateral];
        return DebtMath.toAssetsUp(position.debtShares, market.totalDebt, market.totalShares);
    }

    function _collateralValue(Position storage position) private view returns (uint256) {
        address collateral = position.collateral;
        return Math.mulDiv(position.collateralAmount, oracle.price(collateral), _markets[collateral].unit);
    }

    function _requireWithinBorrowLtv(uint256 positionId) private view {
        Position storage position = _positions[positionId];
        uint256 debt = _debtOf(position);
        // no price needed, so a debt-free position can always be emptied
        if (debt == 0) return;
        uint256 maxDebt =
            _collateralValue(position) * _configs[position.collateral].borrowLtvBps / DebtMath.BPS;
        if (debt > maxDebt) revert ExceedsBorrowLtv(debt, maxDebt);
    }

    // ------------------------------------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------------------------------------

    function getPosition(uint256 positionId) external view returns (Position memory) {
        return _positions[positionId];
    }

    /// @notice Debt including fees that have not been charged yet.
    function debtOf(uint256 positionId) public view returns (uint256) {
        Position storage position = _positions[positionId];
        address collateral = position.collateral;
        return DebtMath.toAssetsUp(
            position.debtShares, _pendingTotalDebt(collateral), _markets[collateral].totalShares
        );
    }

    /// @notice Whether the position is above its liquidation LTV. Reverts when the price is unavailable.
    /// @dev Does not look at auction capacity, so `liquidate` can still revert.
    function isLiquidatable(uint256 positionId) external view returns (bool) {
        uint256 debt = debtOf(positionId);
        if (debt == 0) return false;
        Position storage position = _positions[positionId];
        return
            debt > _collateralValue(position) * _configs[position.collateral].liquidationLtvBps / DebtMath.BPS;
    }

    // TODO: on-chain tokenURI
}
