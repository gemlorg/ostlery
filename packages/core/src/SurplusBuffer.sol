// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IOstleryDollar} from "./interfaces/IOstleryDollar.sol";
import {ISavingsVault} from "./interfaces/ISavingsVault.sol";
import {ISurplusBuffer} from "./interfaces/ISurplusBuffer.sol";

/// @title SurplusBuffer
/// @notice Collects fees and penalties and absorbs bad debt. What exceeds the target is shared between the savings
///         vault and the treasury.
contract SurplusBuffer is ISurplusBuffer, AccessManaged {
    using SafeERC20 for IERC20;

    struct DistributionConfig {
        address treasury;
        uint16 savingsShareBps;
        uint128 target; // kept as a first-loss reserve
        uint128 minDistribution; // savings streams cannot overlap, so a tiny one would block the next for its duration
    }

    uint256 private constant BPS = 10_000;
    /// @dev Shares of the first 1 OSTD deposited. With fewer in circulation a good part of a stream would accrue to the
    ///      vault's virtual shares, which nobody can redeem.
    uint256 private constant MIN_SAVINGS_SUPPLY = 1e24;

    IOstleryDollar public immutable ostd;
    ISavingsVault public immutable savings;

    DistributionConfig public distributionConfig;
    /// @notice OSTD in circulation that no debt stands behind.
    uint256 public badDebt;

    event DistributionConfigSet(DistributionConfig config);
    event BadDebtRecorded(uint256 amount);
    event BadDebtSettled(uint256 amount);
    event Distributed(uint256 toSavings, uint256 toTreasury);

    error InvalidDistributionConfig();
    error BadDebtOutstanding(uint256 badDebt);
    error BelowMinDistribution();
    error StreamActive();
    error NoSavers();

    constructor(address authority_, IOstleryDollar ostd_, ISavingsVault savings_) AccessManaged(authority_) {
        ostd = ostd_;
        savings = savings_;
    }

    function setDistributionConfig(DistributionConfig calldata config) external restricted {
        if (config.treasury == address(0) || config.savingsShareBps > BPS || config.minDistribution == 0) {
            revert InvalidDistributionConfig();
        }
        distributionConfig = config;
        emit DistributionConfigSet(config);
    }

    function recordBadDebt(uint256 amount) external restricted {
        badDebt += amount;
        emit BadDebtRecorded(amount);
    }

    /// @notice Burns the buffer's OSTD against bad debt. Anyone can call it, and anyone can send OSTD here first to
    ///         help cover a loss.
    function settle() public returns (uint256 settled) {
        settled = Math.min(badDebt, ostd.balanceOf(address(this)));
        if (settled == 0) return 0;
        badDebt -= settled;
        ostd.burn(address(this), settled);
        emit BadDebtSettled(settled);
    }

    /// @notice Pays out everything above the target. Anyone can call it once the previous savings stream has ended.
    function distribute() external returns (uint256 toSavings, uint256 toTreasury) {
        settle();
        if (badDebt != 0) revert BadDebtOutstanding(badDebt);

        DistributionConfig memory config = distributionConfig;
        if (config.treasury == address(0)) revert InvalidDistributionConfig();
        uint256 balance = ostd.balanceOf(address(this));
        if (balance < uint256(config.target) + config.minDistribution) revert BelowMinDistribution();

        uint256 excess = balance - config.target;
        toSavings = excess * config.savingsShareBps / BPS;
        toTreasury = excess - toSavings;
        if (toSavings != 0) {
            if (block.timestamp < savings.streamEnd()) revert StreamActive();
            if (savings.totalSupply() < MIN_SAVINGS_SUPPLY) revert NoSavers();
            IERC20(address(ostd)).forceApprove(address(savings), toSavings);
            savings.notifyReward(toSavings);
        }
        if (toTreasury != 0) IERC20(address(ostd)).safeTransfer(config.treasury, toTreasury);
        emit Distributed(toSavings, toTreasury);
    }
}
