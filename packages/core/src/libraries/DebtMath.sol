// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

/// @notice Share accounting for market debt, and fee compounding.
/// @dev Shares start at one per wei of debt. There are no virtual shares: the minimum debt per position keeps
///      a market with outstanding shares far away from the sizes where the share price can be skewed.
library DebtMath {
    uint256 internal constant RAY = 1e27;
    uint256 internal constant BPS = 10_000;

    function toSharesUp(uint256 assets, uint256 totalDebt, uint256 totalShares)
        internal
        pure
        returns (uint256)
    {
        if (totalShares == 0) return assets;
        return Math.mulDiv(assets, totalShares, totalDebt, Math.Rounding.Ceil);
    }

    function toSharesDown(uint256 assets, uint256 totalDebt, uint256 totalShares)
        internal
        pure
        returns (uint256)
    {
        if (totalShares == 0) return assets;
        return Math.mulDiv(assets, totalShares, totalDebt);
    }

    function toAssetsUp(uint256 shares, uint256 totalDebt, uint256 totalShares)
        internal
        pure
        returns (uint256)
    {
        if (shares == 0) return 0;
        return Math.mulDiv(shares, totalDebt, totalShares, Math.Rounding.Ceil);
    }

    /// @return Interest owed on `debt` after `elapsed` seconds at `feePerSecond`, rounded down.
    function interest(uint256 debt, uint256 feePerSecond, uint256 elapsed) internal pure returns (uint256) {
        if (debt == 0 || elapsed == 0 || feePerSecond == 0) return 0;
        uint256 growth = FixedPointMathLib.rpow(RAY + feePerSecond, elapsed, RAY);
        return Math.mulDiv(debt, growth - RAY, RAY);
    }
}
