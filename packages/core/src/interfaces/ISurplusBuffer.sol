// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ISurplusBuffer {
    function badDebt() external view returns (uint256);
    function recordBadDebt(uint256 amount) external;
    function settle() external returns (uint256 settled);
    function distribute() external returns (uint256 toSavings, uint256 toTreasury);
}
