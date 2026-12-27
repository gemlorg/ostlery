// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

interface IPositionLedger is IERC721 {
    struct MarketConfig {
        uint16 borrowLtvBps; // max LTV after a borrow or a withdrawal
        uint16 liquidationLtvBps; // above this LTV anyone can liquidate
        uint16 penaltyBps; // added to the debt being auctioned
        uint80 feePerSecond; // stability fee, compounding, ray (1e27)
        uint128 debtCeiling;
        uint128 minDebt; // a position owes either nothing or at least this
        uint128 maxAuctionDebt; // soft cap on principal under auction at once
    }

    struct Market {
        uint128 totalDebt;
        uint128 totalShares;
        uint128 totalCollateral;
        uint64 lastAccrual;
        uint64 unit; // 10 ** decimals, zero when not listed
    }

    struct Position {
        address collateral;
        uint128 collateralAmount;
        uint128 debtShares;
    }

    function open(address collateral, address to) external returns (uint256 positionId);
    function deposit(uint256 positionId, uint256 amount) external;
    function withdraw(uint256 positionId, uint256 amount, address to) external;
    function borrow(uint256 positionId, uint256 amount, address to) external;
    function repay(uint256 positionId, uint256 amount) external returns (uint256 repaid);
    function liquidate(uint256 positionId) external returns (uint256 auctionId);
    function returnCollateral(uint256 positionId, uint256 amount) external;

    function accrue(address collateral) external;

    function positionCount() external view returns (uint256);
    function getPosition(uint256 positionId) external view returns (Position memory);
    function getMarket(address collateral) external view returns (Market memory);
    function getMarketConfig(address collateral) external view returns (MarketConfig memory);
    function debtOf(uint256 positionId) external view returns (uint256);
    function isLiquidatable(uint256 positionId) external view returns (bool);
    function minDebtOf(address collateral) external view returns (uint256);
}
