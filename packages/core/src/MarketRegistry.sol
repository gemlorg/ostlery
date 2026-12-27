// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IOstleryDollar} from "./interfaces/IOstleryDollar.sol";
import {IPositionLedger} from "./interfaces/IPositionLedger.sol";
import {DebtMath} from "./libraries/DebtMath.sol";

/// @title MarketRegistry
/// @notice Collateral markets: parameters, debt totals and stability fee accrual.
abstract contract MarketRegistry is AccessManaged, IPositionLedger {
    using SafeCast for uint256;

    /// @notice 100% a year, compounding.
    uint256 public constant MAX_FEE_PER_SECOND = 21_979_553_151_239_153_027;
    uint256 public constant MIN_MIN_DEBT = 1e18;

    IOstleryDollar public immutable ostd;
    /// @notice Receives stability fees.
    address public immutable surplusBuffer;

    /// @notice Cap on debt across all markets. Fees can push the total past it; new borrowing cannot.
    uint256 public globalDebtCeiling;
    /// @notice Sum of `totalDebt` over all markets, as of each market's last accrual.
    uint256 public globalDebt;

    address[] internal _collaterals;
    mapping(address collateral => Market) internal _markets;
    mapping(address collateral => MarketConfig) internal _configs;
    mapping(address collateral => bool) public borrowPaused;

    event MarketListed(address indexed collateral);
    event MarketConfigSet(address indexed collateral, MarketConfig config);
    event GlobalDebtCeilingSet(uint256 ceiling);
    event BorrowPausedSet(address indexed collateral, bool paused);
    event Accrued(address indexed collateral, uint256 interest);

    error MarketNotListed(address collateral);
    error MarketAlreadyListed(address collateral);
    error InvalidMarketConfig();
    error UnsupportedDecimals(uint8 decimals);

    constructor(IOstleryDollar ostd_, address surplusBuffer_) {
        ostd = ostd_;
        surplusBuffer = surplusBuffer_;
    }

    // ------------------------------------------------------------------------------------------------
    // Governance
    // ------------------------------------------------------------------------------------------------

    /// @notice Lists `collateral`. Fee-on-transfer and rebasing tokens are not supported.
    function listMarket(address collateral, MarketConfig calldata config) external restricted {
        if (_markets[collateral].unit != 0) revert MarketAlreadyListed(collateral);
        if (collateral == address(ostd)) revert InvalidMarketConfig();
        uint8 decimals = IERC20Metadata(collateral).decimals();
        if (decimals < 6 || decimals > 18) revert UnsupportedDecimals(decimals);

        _markets[collateral].unit = uint64(10 ** decimals);
        _markets[collateral].lastAccrual = uint64(block.timestamp);
        _collaterals.push(collateral);
        emit MarketListed(collateral);
        _setConfig(collateral, config);
    }

    function setMarketConfig(address collateral, MarketConfig calldata config) external restricted {
        // charge the old fee for the time it applied
        _accrue(collateral);
        _setConfig(collateral, config);
    }

    function setGlobalDebtCeiling(uint256 ceiling) external restricted {
        globalDebtCeiling = ceiling;
        emit GlobalDebtCeilingSet(ceiling);
    }

    function setBorrowPaused(address collateral, bool paused) external restricted {
        _requireListed(collateral);
        borrowPaused[collateral] = paused;
        emit BorrowPausedSet(collateral, paused);
    }

    function _setConfig(address collateral, MarketConfig calldata config) private {
        // A liquidation at the threshold has to be able to pay the penalty out of the collateral.
        uint256 debtWithPenalty =
            uint256(config.liquidationLtvBps) * (DebtMath.BPS + config.penaltyBps) / DebtMath.BPS;
        if (
            config.borrowLtvBps == 0 || config.borrowLtvBps >= config.liquidationLtvBps
                || debtWithPenalty >= DebtMath.BPS || config.feePerSecond > MAX_FEE_PER_SECOND
                || config.minDebt < MIN_MIN_DEBT || config.maxAuctionDebt < config.minDebt
        ) revert InvalidMarketConfig();
        _configs[collateral] = config;
        emit MarketConfigSet(collateral, config);
    }

    // ------------------------------------------------------------------------------------------------
    // Accrual
    // ------------------------------------------------------------------------------------------------

    /// @notice Charges the stability fee accumulated since the last accrual. Anyone can call it.
    function accrue(address collateral) external {
        _accrue(collateral);
    }

    function _accrue(address collateral) internal {
        _requireListed(collateral);
        Market storage market = _markets[collateral];
        uint256 elapsed = block.timestamp - market.lastAccrual;
        if (elapsed == 0) return;
        market.lastAccrual = uint64(block.timestamp);

        uint256 interest = DebtMath.interest(market.totalDebt, _configs[collateral].feePerSecond, elapsed);
        if (interest == 0) return;
        market.totalDebt += interest.toUint128();
        globalDebt += interest;
        ostd.mint(surplusBuffer, interest);
        emit Accrued(collateral, interest);
    }

    /// @dev Market debt including the fee that has not been charged yet.
    function _pendingTotalDebt(address collateral) internal view returns (uint256) {
        Market storage market = _markets[collateral];
        uint256 elapsed = block.timestamp - market.lastAccrual;
        return
            market.totalDebt + DebtMath.interest(market.totalDebt, _configs[collateral].feePerSecond, elapsed);
    }

    function _requireListed(address collateral) internal view {
        if (_markets[collateral].unit == 0) revert MarketNotListed(collateral);
    }

    // ------------------------------------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------------------------------------

    function getMarket(address collateral) external view returns (Market memory) {
        return _markets[collateral];
    }

    function getMarketConfig(address collateral) external view returns (MarketConfig memory) {
        return _configs[collateral];
    }

    function minDebtOf(address collateral) external view returns (uint256) {
        return _configs[collateral].minDebt;
    }

    function collaterals() external view returns (address[] memory) {
        return _collaterals;
    }
}
