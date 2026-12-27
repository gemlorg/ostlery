// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title Savings OSTD (sOSTD)
/// @notice ERC-4626 vault over OSTD. Rewards from the surplus buffer are released linearly over a week, so there is
///         nothing to gain from depositing just before a distribution and leaving right after it.
contract SavingsVault is ERC4626, AccessManaged {
    using SafeERC20 for IERC20;

    uint256 public constant STREAM_DURATION = 7 days;

    uint256 public streamAmount;
    uint256 public streamEnd;
    /// @notice Sender of the current stream. Gets back what is left when everybody leaves.
    address public rewardSource;

    event RewardNotified(uint256 amount, uint256 streamEnd);
    event RewardReturned(uint256 amount);

    error PreviousStreamActive();
    error ZeroShares();

    constructor(address authority_, IERC20 ostd_)
        ERC20("Savings Ostlery Dollar", "sOSTD")
        ERC4626(ostd_)
        AccessManaged(authority_)
    {}

    /// @notice Pulls `amount` from the caller and starts releasing it.
    function notifyReward(uint256 amount) external restricted {
        if (block.timestamp < streamEnd) revert PreviousStreamActive();
        rewardSource = msg.sender;
        streamAmount = amount;
        streamEnd = block.timestamp + STREAM_DURATION;
        IERC20(asset()).safeTransferFrom(msg.sender, address(this), amount);
        emit RewardNotified(amount, streamEnd);
    }

    /// @notice Rewards received but not released yet.
    function lockedRewards() public view returns (uint256) {
        if (block.timestamp >= streamEnd) return 0;
        return Math.mulDiv(streamAmount, streamEnd - block.timestamp, STREAM_DURATION, Math.Rounding.Ceil);
    }

    function totalAssets() public view override returns (uint256) {
        return IERC20(asset()).balanceOf(address(this)) - lockedRewards();
    }

    /// @dev Without this a deposit worth less than one share would be taken for nothing.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        if (shares == 0) revert ZeroShares();
        super._deposit(caller, receiver, assets, shares);
    }

    /// @dev A stream that runs into an empty vault would belong to nobody and inflate the share price for the next
    ///      depositor, so the last withdrawal cancels it.
    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
    {
        super._withdraw(caller, receiver, owner, assets, shares);
        if (totalSupply() != 0 || rewardSource == address(0)) return;
        uint256 left = IERC20(asset()).balanceOf(address(this));
        streamAmount = 0;
        streamEnd = block.timestamp;
        if (left == 0) return;
        IERC20(asset()).safeTransfer(rewardSource, left);
        emit RewardReturned(left);
    }

    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }
}
