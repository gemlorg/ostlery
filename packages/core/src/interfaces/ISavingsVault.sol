// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

interface ISavingsVault is IERC4626 {
    function streamEnd() external view returns (uint256);
    function lockedRewards() external view returns (uint256);
    function notifyReward(uint256 amount) external;
}
