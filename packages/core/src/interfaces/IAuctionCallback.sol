// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IAuctionCallback {
    /// @notice Called on the taker after the collateral has been sent and before `cost` OSTD is burned
    ///         from it, so the taker can sell the collateral to fund the purchase.
    function onAuctionTake(
        uint256 auctionId,
        address collateral,
        uint256 slice,
        uint256 cost,
        bytes calldata data
    ) external;
}
