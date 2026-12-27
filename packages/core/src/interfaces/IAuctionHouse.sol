// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IAuctionHouse {
    struct Auction {
        address collateral;
        uint64 startedAt;
        uint32 duration;
        address keeper;
        uint64 unit; // 10 ** collateral decimals
        uint256 positionId;
        uint128 lot; // collateral still for sale
        uint128 principal; // debt still to recover
        uint128 penalty; // penalty still to recover, paid after principal
        uint128 startPrice;
        uint128 endPrice;
    }

    function start(
        address collateral,
        uint256 positionId,
        uint256 lot,
        uint256 principal,
        uint256 penalty,
        address keeper
    ) external returns (uint256 auctionId);

    function take(uint256 auctionId, uint256 maxLot, uint256 maxPrice, address to, bytes calldata data)
        external
        returns (uint256 slice, uint256 cost);

    function restart(uint256 auctionId) external;

    function principalInAuction(address collateral) external view returns (uint256);
    function totalPrincipalInAuction() external view returns (uint256);
    function auctionCount() external view returns (uint256);
    function getAuction(uint256 auctionId) external view returns (Auction memory);
    function currentPrice(uint256 auctionId) external view returns (uint256);
    function isStale(uint256 auctionId) external view returns (bool);
}
