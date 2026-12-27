// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IOracleHub {
    /// @notice USD price of one whole token of `asset`, 18 decimals. Reverts if no feed gives a usable answer.
    function price(address asset) external view returns (uint256);
}
