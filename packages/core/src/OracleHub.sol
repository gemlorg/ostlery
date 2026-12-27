// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {
    AggregatorV3Interface
} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {IOracleHub} from "./interfaces/IOracleHub.sol";

/// @title OracleHub
/// @notice Maps assets to a primary feed and an optional fallback, and normalises answers to 18 decimals.
/// @dev The fallback is used only when the primary reverts, is stale, or is out of bounds. The two are never
///      averaged or compared.
contract OracleHub is IOracleHub, AccessManaged {
    struct FeedConfig {
        address primary;
        uint32 primaryHeartbeat;
        address fallbackFeed; // zero when there is none
        uint32 fallbackHeartbeat;
        uint128 minPrice; // 18 decimals; answers outside [minPrice, maxPrice] are rejected
        uint128 maxPrice;
    }

    mapping(address asset => FeedConfig) private _feeds;

    event FeedSet(address indexed asset, FeedConfig config);

    error InvalidFeedConfig();
    error PriceUnavailable(address asset);

    constructor(address authority_) AccessManaged(authority_) {}

    function setFeed(address asset, FeedConfig calldata config) external restricted {
        if (
            asset == address(0) || config.primary == address(0) || config.primaryHeartbeat == 0
                || config.minPrice == 0 || config.minPrice >= config.maxPrice
        ) revert InvalidFeedConfig();
        if (AggregatorV3Interface(config.primary).decimals() > 18) revert InvalidFeedConfig();
        if (config.fallbackFeed != address(0)) {
            if (config.fallbackHeartbeat == 0 || config.fallbackFeed == config.primary) {
                revert InvalidFeedConfig();
            }
            if (AggregatorV3Interface(config.fallbackFeed).decimals() > 18) revert InvalidFeedConfig();
        }
        _feeds[asset] = config;
        emit FeedSet(asset, config);
    }

    /// @inheritdoc IOracleHub
    function price(address asset) external view returns (uint256) {
        FeedConfig memory config = _feeds[asset];
        uint256 answer = _read(config.primary, config.primaryHeartbeat, config);
        if (answer == 0) answer = _read(config.fallbackFeed, config.fallbackHeartbeat, config);
        if (answer == 0) revert PriceUnavailable(asset);
        return answer;
    }

    function getFeed(address asset) external view returns (FeedConfig memory) {
        return _feeds[asset];
    }

    /// @dev Returns 0 for any answer that must not be used.
    function _read(address feed, uint256 heartbeat, FeedConfig memory config) private view returns (uint256) {
        if (feed == address(0)) return 0;
        try AggregatorV3Interface(feed).latestRoundData() returns (
            uint80, int256 answer, uint256, uint256 updatedAt, uint80
        ) {
            if (answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp) return 0;
            if (block.timestamp - updatedAt > heartbeat) return 0;
            if (uint256(answer) > type(uint128).max) return 0;
            uint256 scaled = uint256(answer) * 10 ** (18 - AggregatorV3Interface(feed).decimals());
            if (scaled < config.minPrice || scaled > config.maxPrice) return 0;
            return scaled;
        } catch {
            return 0;
        }
    }
}
