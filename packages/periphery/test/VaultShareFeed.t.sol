// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";
import {MockERC20} from "@ostlery/core-test/mocks/MockERC20.sol";
import {MockFeed} from "@ostlery/core-test/mocks/MockFeed.sol";
import {VaultShareFeed} from "../src/adapters/VaultShareFeed.sol";

contract MockVault is ERC4626 {
    constructor(IERC20 asset_) ERC20("vault", "vault") ERC4626(asset_) {}
}

contract VaultShareFeedTest is Test {
    MockERC20 internal asset = new MockERC20("Asset", "AST", 18);
    MockVault internal vault = new MockVault(asset);
    MockFeed internal feed = new MockFeed(8, 2000e8);
    VaultShareFeed internal shareFeed;

    function setUp() public {
        asset.mint(address(this), 100e18);
        asset.approve(address(vault), 100e18);
        vault.deposit(100e18, address(this));
        shareFeed = new VaultShareFeed(vault, feed, 1000);
    }

    function _answer() internal view returns (int256 answer) {
        (, answer,,,) = shareFeed.latestRoundData();
    }

    function test_FollowsRateWithinCap() public {
        assertEq(_answer(), 2000e8);
        skip(365 days);
        asset.mint(address(vault), 5e18);
        assertApproxEqAbs(_answer(), 2100e8, 1);
    }

    function test_DonationIsCapped() public {
        asset.mint(address(vault), 100e18);
        assertEq(_answer(), 2000e8);
        skip(365 days);
        assertEq(_answer(), 2200e8);
    }

    function test_BadAnswerStaysBad() public {
        feed.set(-1);
        assertEq(_answer(), 0);
    }
}
