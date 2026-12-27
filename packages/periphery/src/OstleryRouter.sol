// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {PegModule} from "@ostlery/core/PegModule.sol";
import {PositionLedger} from "@ostlery/core/PositionLedger.sol";
import {ISavingsVault} from "@ostlery/core/interfaces/ISavingsVault.sol";
import {IWETH9} from "./interfaces/IWETH9.sol";

/// @title OstleryRouter
/// @notice Common multi-step actions in one transaction. Holds nothing between calls.
/// @dev To manage an existing position the router needs ERC-721 approval for it. The ledger then accepts any call from
///      the router, so every function that touches an existing position has to check the caller itself.
contract OstleryRouter {
    using SafeERC20 for IERC20;

    struct Permit {
        uint256 value;
        uint256 deadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    PositionLedger public immutable ledger;
    PegModule public immutable peg;
    ISavingsVault public immutable savings;
    IERC20 public immutable ostd;
    IWETH9 public immutable weth;

    error NotAuthorized(uint256 positionId);
    error UnexpectedEther();
    error NotWethPosition(uint256 positionId);
    error InsufficientShares(uint256 shares, uint256 minShares);

    constructor(PositionLedger ledger_, PegModule peg_, ISavingsVault savings_, IWETH9 weth_) {
        ledger = ledger_;
        peg = peg_;
        savings = savings_;
        weth = weth_;
        ostd = IERC20(address(ledger_.ostd()));
        peg_.asset().forceApprove(address(peg_), type(uint256).max);
        ostd.forceApprove(address(savings_), type(uint256).max);
    }

    receive() external payable {
        if (msg.sender != address(weth)) revert UnexpectedEther();
    }

    modifier onlyPositionManager(uint256 positionId) {
        address owner = ledger.ownerOf(positionId);
        if (
            msg.sender != owner && !ledger.isApprovedForAll(owner, msg.sender)
                && ledger.getApproved(positionId) != msg.sender
        ) revert NotAuthorized(positionId);
        _;
    }

    /// @notice Opens a position for the caller with `collateralAmount` of `collateral` and borrows `borrowAmount`.
    function openAndBorrow(address collateral, uint256 collateralAmount, uint256 borrowAmount)
        external
        returns (uint256 positionId)
    {
        IERC20(collateral).safeTransferFrom(msg.sender, address(this), collateralAmount);
        positionId = _openAndBorrow(collateral, collateralAmount, borrowAmount);
    }

    /// @notice Same as `openAndBorrow`, with the ether sent along as collateral.
    function openAndBorrowWithEther(uint256 borrowAmount) external payable returns (uint256 positionId) {
        weth.deposit{value: msg.value}();
        positionId = _openAndBorrow(address(weth), msg.value, borrowAmount);
    }

    /// @notice Repays up to `repayAmount` and withdraws `withdrawAmount` of the collateral to the caller. Zero skips
    ///         either step.
    function repayAndWithdraw(uint256 positionId, uint256 repayAmount, uint256 withdrawAmount) external {
        _repayAndWithdraw(positionId, repayAmount, withdrawAmount, false);
    }

    /// @notice `repayAndWithdraw` with an OSTD permit for the router instead of an earlier approval.
    function repayAndWithdrawWithPermit(
        uint256 positionId,
        uint256 repayAmount,
        uint256 withdrawAmount,
        Permit calldata permit
    ) external {
        _permit(address(ostd), permit);
        _repayAndWithdraw(positionId, repayAmount, withdrawAmount, false);
    }

    /// @notice `repayAndWithdraw` for WETH positions, paying out ether.
    function repayAndWithdrawEther(uint256 positionId, uint256 repayAmount, uint256 withdrawAmount) external {
        if (ledger.getPosition(positionId).collateral != address(weth)) revert NotWethPosition(positionId);
        _repayAndWithdraw(positionId, repayAmount, withdrawAmount, true);
    }

    /// @notice Swaps `assetIn` of the peg module's reserve asset into OSTD and saves it for the caller.
    function swapAndSave(uint256 assetIn, uint256 minShares) external returns (uint256 shares) {
        peg.asset().safeTransferFrom(msg.sender, address(this), assetIn);
        uint256 amount = peg.swapIn(assetIn, address(this));
        shares = savings.deposit(amount, msg.sender);
        if (shares < minShares) revert InsufficientShares(shares, minShares);
    }

    function _openAndBorrow(address collateral, uint256 collateralAmount, uint256 borrowAmount)
        private
        returns (uint256 positionId)
    {
        positionId = ledger.open(collateral, address(this));
        IERC20(collateral).forceApprove(address(ledger), collateralAmount);
        ledger.deposit(positionId, collateralAmount);
        if (borrowAmount != 0) ledger.borrow(positionId, borrowAmount, msg.sender);
        ledger.transferFrom(address(this), msg.sender, positionId);
    }

    function _repayAndWithdraw(uint256 positionId, uint256 repayAmount, uint256 withdrawAmount, bool asEther)
        private
        onlyPositionManager(positionId)
    {
        // pull only what the ledger will burn, so nothing is left here
        uint256 debt = ledger.debtOf(positionId);
        if (repayAmount > debt) repayAmount = debt;
        if (repayAmount != 0) {
            ostd.safeTransferFrom(msg.sender, address(this), repayAmount);
            ledger.repay(positionId, repayAmount);
        }
        if (withdrawAmount == 0) return;
        if (asEther) {
            ledger.withdraw(positionId, withdrawAmount, address(this));
            weth.withdraw(withdrawAmount);
            Address.sendValue(payable(msg.sender), withdrawAmount);
        } else {
            ledger.withdraw(positionId, withdrawAmount, msg.sender);
        }
    }

    /// @dev Someone can submit the permit first. The allowance is there in that case, so a failure is ignored.
    function _permit(address token, Permit calldata p) private {
        try IERC20Permit(token).permit(msg.sender, address(this), p.value, p.deadline, p.v, p.r, p.s) {}
            catch {}
    }
}
