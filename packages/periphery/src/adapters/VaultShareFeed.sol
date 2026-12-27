// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {
    AggregatorV3Interface
} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title VaultShareFeed
/// @notice Prices one share of an ERC-4626 vault as its exchange rate times the feed of the underlying asset, in the
///         feed interface that OracleHub reads.
/// @dev The rate a vault reports can often be pushed up with a donation. The rate used here is capped to a line that
///      starts at the rate seen on deployment and grows by `maxGrowthBps` a year. A falling rate is passed through.
contract VaultShareFeed is AggregatorV3Interface {
    uint256 private constant BPS = 10_000;

    IERC4626 public immutable vault;
    AggregatorV3Interface public immutable assetFeed;
    uint256 public immutable maxGrowthBps;
    uint256 public immutable startRate;
    uint256 public immutable startedAt;

    uint256 private immutable _oneShare;
    uint256 private immutable _oneAsset;

    constructor(IERC4626 vault_, AggregatorV3Interface assetFeed_, uint256 maxGrowthBps_) {
        vault = vault_;
        assetFeed = assetFeed_;
        maxGrowthBps = maxGrowthBps_;
        _oneShare = 10 ** vault_.decimals();
        _oneAsset = 10 ** IERC20Metadata(vault_.asset()).decimals();
        startRate = vault_.convertToAssets(_oneShare);
        startedAt = block.timestamp;
        require(startRate != 0, "VaultShareFeed/zero-rate");
    }

    /// @notice Assets per whole share, after the cap.
    function rate() public view returns (uint256) {
        uint256 cap = startRate + startRate * maxGrowthBps * (block.timestamp - startedAt) / (BPS * 365 days);
        return Math.min(vault.convertToAssets(_oneShare), cap);
    }

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt_, uint256 updatedAt, uint80 answeredInRound)
    {
        (roundId, answer, startedAt_, updatedAt, answeredInRound) = assetFeed.latestRoundData();
        answer = answer > 0 ? int256(Math.mulDiv(uint256(answer), rate(), _oneAsset)) : int256(0);
    }

    function getRoundData(uint80) external pure returns (uint80, int256, uint256, uint256, uint80) {
        revert("VaultShareFeed/no-history");
    }

    function decimals() external view returns (uint8) {
        return assetFeed.decimals();
    }

    function description() external pure returns (string memory) {
        return "ERC-4626 share / USD";
    }

    function version() external pure returns (uint256) {
        return 1;
    }
}
