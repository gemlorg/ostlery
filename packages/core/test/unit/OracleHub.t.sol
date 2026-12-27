// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {OracleHub} from "../../src/OracleHub.sol";
import {BaseTest} from "../utils/BaseTest.sol";

contract OracleHubTest is BaseTest {
    function test_NormalisesDecimals() public view {
        assertEq(oracle.price(address(weth)), 2000e18);
        assertEq(oracle.price(address(wbtc)), 60_000e18);
        assertEq(oracle.price(address(usdc)), 1e18);
    }

    function test_FallsBackWhenPrimaryIsStale() public {
        wethFallback.set(1990e18);
        skip(1 hours);
        assertEq(oracle.price(address(weth)), 2000e18);
        skip(1);
        assertEq(oracle.price(address(weth)), 1990e18);
    }

    function test_FallsBackWhenPrimaryReverts() public {
        wethFallback.set(1990e18);
        wethFeed.setBroken(true);
        assertEq(oracle.price(address(weth)), 1990e18);
    }

    function test_FallsBackWhenOutOfBounds() public {
        wethFeed.set(1);
        assertEq(oracle.price(address(weth)), 2000e18);
        wethFeed.set(-5);
        assertEq(oracle.price(address(weth)), 2000e18);
    }

    function test_RevertsWithoutUsableFeed() public {
        skip(1 hours + 1);
        vm.expectRevert(abi.encodeWithSelector(OracleHub.PriceUnavailable.selector, address(wbtc)));
        oracle.price(address(wbtc));

        vm.expectRevert(abi.encodeWithSelector(OracleHub.PriceUnavailable.selector, address(this)));
        oracle.price(address(this));
    }

    function test_FutureTimestampRejected() public {
        wbtcFeed.setUpdatedAt(block.timestamp + 1);
        vm.expectRevert();
        oracle.price(address(wbtc));
    }
}
